//
//  QBTCChainService.swift
//  VultisigApp
//
//  Reads QBTC chain state needed by the claim-flow gates:
//  - the `ClaimWithProofDisabled` kill-switch on the chain params.
//  - genesis UTXO snapshot readiness.
//  - per-UTXO `entitled_amount` to filter the claimable set.
//
//  The cosmos auth/account/broadcast paths used to assemble a
//  `MsgClaimWithProof` on the client side are GONE under qbtc#158:
//  the proof service signs and broadcasts the tx itself.
//
//  Mirrors vultisig-sdk/.../getClaimWithProofDisabled.ts.
//

import Foundation
import OSLog

enum QBTCChainServiceError: LocalizedError {
    case invalidParamValue(String)
    case invalidSnapshotState

    var errorDescription: String? {
        switch self {
        case .invalidParamValue(let raw):
            return "Invalid QBTC param value: \(raw)"
        case .invalidSnapshotState:
            return "Invalid QBTC genesis snapshot state"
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

private struct QBTCAbciResponse: Decodable {
    let code: Int
    let value: Data?
}

final class QBTCChainService: Sendable {
    private let httpClient: HTTPClientProtocol
    private let logger = Log.qbtc.other

    init(httpClient: HTTPClientProtocol = HTTPClient()) {
        self.httpClient = httpClient
    }

    /// Fetches the chain's claim eligibility for a single UTXO. 404 → not
    /// indexed by bifrost yet; `entitled_amount == 0` → already claimed;
    /// otherwise claimable with the chain's `entitled_amount` (which the
    /// chain will mint exactly, even if blockchair reports a different
    /// `value`).
    func fetchUtxoStatus(txid: String, vout: UInt32) async throws -> QBTCUtxoStatus {
        let response = try await httpClient.request(QBTCChainAPI.utxo(txid: txid, vout: vout))
        if response.response.statusCode == 404 {
            return .notIndexed
        }
        let decoded = try JSONDecoder().decode(QBTCUtxoQueryResponse.self, from: response.data)
        let entitled = UInt64(decoded.utxo.entitledAmount) ?? 0
        if entitled == 0 {
            return .claimed
        }
        return .claimable(entitledAmount: entitled)
    }

    /// Fans out per-UTXO chain-state queries in parallel and keeps only
    /// claimable entries. The displayed amount is replaced with the chain's
    /// `entitled_amount` so totals match what will actually be minted.
    ///
    /// Fail-open on transient errors (network, 5xx, decode failure): the
    /// UTXO is kept with its original blockchair amount. Hiding a UTXO the
    /// user can see in their BTC wallet is worse than letting the broadcast
    /// reject it. Only definite "claimed" / "not indexed" responses filter.
    func filterClaimable(_ utxos: [ClaimableUtxo]) async -> [ClaimableUtxo] {
        guard !utxos.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, ClaimableUtxo?).self) { group in
            for (index, utxo) in utxos.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return (index, utxo) }
                    do {
                        let status = try await self.fetchUtxoStatus(txid: utxo.txid, vout: utxo.vout)
                        switch status {
                        case .claimable(let entitled):
                            return (index, ClaimableUtxo(
                                txid: utxo.txid,
                                vout: utxo.vout,
                                amount: entitled,
                                blockHeight: utxo.blockHeight
                            ))
                        case .claimed:
                            self.logger.debug("filtering claimed UTXO \(utxo.txid, privacy: .public):\(utxo.vout, privacy: .public)")
                            return (index, nil)
                        case .notIndexed:
                            self.logger.debug("filtering not-indexed UTXO \(utxo.txid, privacy: .public):\(utxo.vout, privacy: .public)")
                            return (index, nil)
                        }
                    } catch {
                        self.logger.warning("UTXO status query failed for \(utxo.txid, privacy: .public):\(utxo.vout, privacy: .public) — keeping as fail-open: \(error.localizedDescription)")
                        return (index, utxo)
                    }
                }
            }
            var collected: [(Int, ClaimableUtxo?)] = []
            for await result in group {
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

    /// Claims are accepted only when every genesis UTXO chunk has been loaded.
    func isGenesisSnapshotLoaded() async throws -> Bool {
        // The loaded count is an unsigned 64-bit big-endian collection value. Those bytes
        // are also the next chunk's key suffix. An absent count means zero.
        let nextChunk = try await snapshotStoreValue(key: Data("genesis_chunks_loaded".utf8))
            ?? Data(repeating: 0, count: MemoryLayout<UInt64>.size)
        guard nextChunk.count == MemoryLayout<UInt64>.size else {
            throw QBTCChainServiceError.invalidSnapshotState
        }
        let nextHashKey = Data("genesis_chunk_hashes".utf8) + nextChunk
        // No hash for the next chunk means the snapshot is complete or there is no snapshot.
        return try await snapshotStoreValue(key: nextHashKey) == nil
    }

    private func snapshotStoreValue(key: Data) async throws -> Data? {
        let response = try await httpClient.request(
            QBTCChainAPI.snapshotValue(key: key),
            responseType: QBTCAbciResponse.self
        )
        guard response.data.code == 0 else {
            throw QBTCChainServiceError.invalidSnapshotState
        }
        guard let value = response.data.value, !value.isEmpty else { return nil }
        return value
    }

    /// Fetches the `MinUtxoConfirmationBlocks` chain param: the number of
    /// Bitcoin confirmations a UTXO needs before the chain will accept a
    /// claim against it (live value = 144). Used by the confirmation gate
    /// to hide UTXOs the chain would reject at broadcast time.
    func minUtxoConfirmationBlocks() async throws -> UInt32 {
        let response = try await httpClient.request(
            QBTCChainAPI.params(name: "MinUtxoConfirmationBlocks"),
            responseType: QBTCParamResponse.self
        )
        return try Self.parseConfirmationBlocks(response.data.param.value)
    }

    /// Filters out UTXOs that do not yet have `minConfirmations` Bitcoin
    /// confirmations, so the user can't pick one the chain would reject with
    /// "no valid claimable UTXOs found".
    ///
    /// Confirmations are computed as `tip - blockHeight + 1`. A `nil`
    /// `blockHeight` (mempool / freshly-mined / Blockchair omitted
    /// `block_id`) counts as 0 confirmations and is always hidden.
    ///
    /// Fail-open policy: if the BTC tip is unknown (`btcTipHeight == nil` —
    /// e.g. Blockchair omitted `context.state`) the gate can't prove any
    /// UTXO is under-confirmed, so it keeps everything rather than hiding
    /// UTXOs the user can see in their wallet. This mirrors
    /// `filterClaimable`'s fail-open stance and is also applied by callers
    /// when the param fetch itself fails. A UTXO with a known height that is
    /// *provably* under-confirmed (including `nil` height ⇒ 0) is always
    /// hidden.
    func filterSufficientlyConfirmed(
        _ utxos: [ClaimableUtxo],
        btcTipHeight: UInt32?,
        minConfirmations: UInt32
    ) -> [ClaimableUtxo] {
        guard let btcTipHeight else {
            logger.warning("BTC tip height unavailable — skipping QBTC confirmation gate (fail-open)")
            return utxos
        }
        return utxos.filter { utxo in
            let confirmations = Self.confirmations(blockHeight: utxo.blockHeight, tipHeight: btcTipHeight)
            let isConfirmed = confirmations >= minConfirmations
            if !isConfirmed {
                logger.debug("filtering under-confirmed UTXO \(utxo.txid, privacy: .public):\(utxo.vout, privacy: .public) — \(confirmations, privacy: .public)/\(minConfirmations, privacy: .public) confs")
            }
            return isConfirmed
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

    /// Bitcoin confirmations for a UTXO mined at `blockHeight` given the
    /// current `tipHeight`. The mining block itself counts as the first
    /// confirmation (`tip - height + 1`). A `nil` height (unconfirmed /
    /// mempool) ⇒ 0. Clamped at 0 so a tip that briefly lags the UTXO's
    /// height (reorg / stale cache) never underflows.
    static func confirmations(blockHeight: UInt32?, tipHeight: UInt32) -> UInt32 {
        guard let blockHeight, tipHeight >= blockHeight else { return 0 }
        return tipHeight - blockHeight + 1
    }

}
