//
//  QBTCChainService.swift
//  VultisigApp
//
//  Reads QBTC chain state needed by the claim-flow gates:
//  - the `ClaimWithProofDisabled` kill-switch on the chain params.
//  - per-UTXO `entitled_amount` to filter the claimable set.
//
//  The cosmos auth/account/broadcast paths used to assemble a
//  `MsgClaimWithProof` on the client side are GONE under qbtc#158:
//  the proof service signs and broadcasts the tx itself.
//
//  Mirrors vultisig-sdk/.../getClaimWithProofDisabled.ts.
//

import Foundation

enum QBTCChainServiceError: LocalizedError {
    case invalidParamValue(String)

    var errorDescription: String? {
        switch self {
        case .invalidParamValue(let raw):
            return "Invalid QBTC param value: \(raw)"
        }
    }
}

/// Response shape for the kill-switch param query.
/// `/cosmos/params/v1beta1/params?subspace=qbtc&key=ClaimWithProofDisabled`.
struct QBTCParamResponse: Codable {
    let param: Param

    struct Param: Codable {
        let key: String
        let value: String
    }
}

final class QBTCChainService: Sendable {
    private let httpClient: HTTPClientProtocol

    init(httpClient: HTTPClientProtocol = HTTPClient()) {
        self.httpClient = httpClient
    }

    /// Fetches the chain's claim eligibility for a single UTXO. 404 → not
    /// indexed by bifrost yet; `entitled_amount == 0` → already claimed;
    /// otherwise claimable with the chain's `entitled_amount` (which the
    /// chain will mint exactly, even if blockchair reports a different
    /// `value`).
    func fetchUtxoStatus(txid: String, vout: UInt32) async throws -> QBTCUtxoStatus {
        let response: HTTPResponse<Data>
        do {
            response = try await httpClient.request(QBTCChainAPI.utxo(txid: txid, vout: vout))
        } catch HTTPError.statusCode(500, let data) {
            // The REST gateway also wraps a missing key in a gRPC code 2 error.
            struct GatewayError: Decodable {
                let code: Int
                let message: String
            }
            if let data,
               let error = try? JSONDecoder().decode(GatewayError.self, from: data),
               error.code == 2,
               error.message.contains("UTXO not found: txid=\(txid) vout=\(vout)") {
                return .notIndexed
            }
            throw HTTPError.statusCode(500, data)
        }
        if response.response.statusCode == 404 {
            return .notIndexed
        }
        let decoded = try JSONDecoder().decode(QBTCUtxoQueryResponse.self, from: response.data)
        guard let entitled = UInt64(decoded.utxo.entitledAmount ?? "0"),
              decoded.utxo.txid == txid, (decoded.utxo.vout ?? 0) == vout else {
            throw HTTPError.invalidResponse
        }
        if entitled == 0 {
            return .claimed
        }
        // ProtoJSON may omit the default height (0), which denotes a genesis UTXO.
        let blockHeight = try Self.parseConfirmationBlocks(decoded.utxo.blockHeight ?? "0")
        return .claimable(entitledAmount: entitled, blockHeight: blockHeight)
    }

    /// Keeps registered, entitled UTXOs, using QBTC's amount and block height.
    /// A failed query cannot establish whether an outpoint is ready to claim.
    func filterClaimable(_ utxos: [ClaimableUtxo]) async throws -> [ClaimableUtxo] {
        guard !utxos.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: (Int, ClaimableUtxo?).self) { group in
            for (index, utxo) in utxos.enumerated() {
                group.addTask {
                    let status = try await self.fetchUtxoStatus(txid: utxo.txid, vout: utxo.vout)
                    switch status {
                    case .claimable(let entitled, let blockHeight):
                        return (index, ClaimableUtxo(
                            txid: utxo.txid,
                            vout: utxo.vout,
                            amount: entitled,
                            blockHeight: blockHeight
                        ))
                    case .claimed, .notIndexed:
                        return (index, nil)
                    }
                }
            }
            var collected: [(Int, ClaimableUtxo?)] = []
            for try await result in group {
                collected.append(result)
            }
            return collected
                .sorted { $0.0 < $1.0 }
                .compactMap { $0.1 }
        }
    }

    /// Returns `true` iff the chain has the `ClaimWithProofDisabled`
    /// param set to a non-zero integer. Fail-closed callers should
    /// treat `nil` / errors as disabled too.
    func isClaimWithProofDisabled() async throws -> Bool {
        let response = try await httpClient.request(
            QBTCChainAPI.params(name: "ClaimWithProofDisabled"),
            responseType: QBTCParamResponse.self
        )
        return try Self.parseDisabledFlag(response.data.param.value)
    }

    /// Fetches the `MinUtxoConfirmationBlocks` chain param: the number of
    /// Bitcoin confirmations a UTXO needs before the chain will accept a
    /// claim against it. Used by the confirmation gate
    /// to hide UTXOs the chain would reject at broadcast time.
    func minUtxoConfirmationBlocks() async throws -> UInt32 {
        let response = try await httpClient.request(
            QBTCChainAPI.params(name: "MinUtxoConfirmationBlocks"),
            responseType: QBTCParamResponse.self
        )
        return try Self.parseConfirmationBlocks(response.data.param.value)
    }

    /// Highest Bitcoin block applied to QBTC state, not the Bitcoin tip.
    func lastProcessedBlock() async throws -> UInt32 {
        struct Response: Decodable {
            let height: String
        }
        let response = try await httpClient.request(
            QBTCChainAPI.lastProcessedBlock,
            responseType: Response.self
        )
        return try Self.parseConfirmationBlocks(response.data.height)
    }

    /// The chain requires processedHeight >= blockHeight + minConfirmations.
    /// Compare by subtraction to avoid overflowing the height addition.
    func filterSufficientlyConfirmed(
        _ utxos: [ClaimableUtxo],
        processedHeight: UInt32,
        minConfirmations: UInt32
    ) -> [ClaimableUtxo] {
        utxos.filter { utxo in
            guard let height = utxo.blockHeight else { return false }
            // Genesis entries and a zero confirmation requirement bypass the gate.
            if height == 0 || minConfirmations == 0 { return true }
            return Self.confirmations(blockHeight: height, processedHeight: processedHeight) >= minConfirmations
        }
    }

    // MARK: - Pure helpers (testable without network)

    /// Parses the kill-switch param value. Mirrors SDK behaviour:
    /// throws on non-numeric, returns `value > 0`.
    static func parseDisabledFlag(_ raw: String) throws -> Bool {
        guard let parsed = Int(raw) else {
            throw QBTCChainServiceError.invalidParamValue(raw)
        }
        return parsed > 0
    }

    /// Parses the `MinUtxoConfirmationBlocks` param value. The chain encodes
    /// it as a JSON-string non-negative integer; throws on anything else.
    static func parseConfirmationBlocks(_ raw: String) throws -> UInt32 {
        guard let parsed = UInt32(raw) else {
            throw QBTCChainServiceError.invalidParamValue(raw)
        }
        return parsed
    }

    /// Number of blocks QBTC has processed after the UTXO's mining block.
    static func confirmations(blockHeight: UInt32?, processedHeight: UInt32) -> UInt32 {
        guard let blockHeight, processedHeight >= blockHeight else { return 0 }
        return processedHeight - blockHeight
    }
}
