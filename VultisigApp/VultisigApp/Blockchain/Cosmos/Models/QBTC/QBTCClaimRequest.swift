//
//  QBTCClaimRequest.swift
//  VultisigApp
//
//  Wire-shape DTOs for the QBTC proof service. Field names match the
//  service's snake_case JSON via explicit CodingKeys.
//  Mirrors vultisig-sdk/.../proofService.ts.
//

import Foundation

/// One UTXO reference in the `/prove` request — `txid` + `vout` only,
/// no amount (the chain doesn't need amount; that's BTC-side data for UI).
struct ClaimProofUtxoRef: Codable, Equatable {
    let txid: String
    let vout: UInt32
}

extension ClaimProofUtxoRef {
    init(_ utxo: ClaimableUtxo) {
        self.init(txid: utxo.txid, vout: utxo.vout)
    }
}

/// Request body for `POST /prove`. `signature` is the base64 65-byte BIP-137
/// compact signature over `QBTCClaimMessage.digest`; `bitcoinAddress` is the
/// P2PKH/P2WPKH address that message names, exactly as stored on the UTXOs.
///
/// `broadcast` enables service-side submission of the resulting
/// `MsgClaimWithProof` (qbtc proof-service PR #158): the service signs the
/// cosmos tx with its own key, pays the fee, and returns `tx_hash` on the
/// response. iOS never builds `MsgClaimWithProof` itself.
struct ClaimProofRequest: Codable, Equatable {
    let signature: String
    let bitcoinAddress: String
    let utxos: [ClaimProofUtxoRef]
    let claimerAddress: String
    let chainId: String
    let broadcast: Bool

    enum CodingKeys: String, CodingKey {
        case signature
        case bitcoinAddress = "bitcoin_address"
        case utxos
        case claimerAddress = "claimer_address"
        case chainId = "chain_id"
        case broadcast
    }
}

extension ClaimProofRequest {
    init(
        compactSignature: Data,
        bitcoinAddress: String,
        utxos: [ClaimableUtxo],
        claimerAddress: String,
        chainId: String,
        broadcast: Bool = true
    ) {
        self.init(
            signature: compactSignature.base64EncodedString(),
            bitcoinAddress: bitcoinAddress,
            utxos: utxos.map(ClaimProofUtxoRef.init),
            claimerAddress: claimerAddress,
            chainId: chainId,
            broadcast: broadcast
        )
    }
}

/// One UTXO entry as returned by `POST /prove`. Echo only; the caller already
/// has the full `ClaimableUtxo` list.
struct ClaimProofResponseUtxo: Codable, Equatable {
    let txid: String
}

/// Response from `POST /prove`. With `broadcast: true` the service may return
/// only `tx_hash`; every other field is an echo of the signed claim and is
/// checked against the request by `validate(against:)` when present.
struct ClaimProofResponse: Codable, Equatable {
    let proof: String?
    let pubKeyHashSha256: String?
    let messageText: String?
    let bitcoinAddress: String?
    let utxos: [ClaimProofResponseUtxo]?
    let claimerAddress: String?
    let txHash: String?

    enum CodingKeys: String, CodingKey {
        case proof
        case pubKeyHashSha256 = "pub_key_hash_sha256"
        case messageText = "message_text"
        case bitcoinAddress = "bitcoin_address"
        case utxos
        case claimerAddress = "claimer_address"
        case txHash = "tx_hash"
    }

    init(
        proof: String? = nil,
        pubKeyHashSha256: String? = nil,
        messageText: String? = nil,
        bitcoinAddress: String? = nil,
        utxos: [ClaimProofResponseUtxo]? = nil,
        claimerAddress: String? = nil,
        txHash: String? = nil
    ) {
        self.proof = proof
        self.pubKeyHashSha256 = pubKeyHashSha256
        self.messageText = messageText
        self.bitcoinAddress = bitcoinAddress
        self.utxos = utxos
        self.claimerAddress = claimerAddress
        self.txHash = txHash
    }
}

enum ClaimProofResponseError: LocalizedError, Equatable {
    case mismatch
    case invalidTxHash

    var errorDescription: String? {
        switch self {
        case .mismatch:
            return "qbtcClaimErrorProofHashMismatch".localized
        case .invalidTxHash:
            return "qbtcClaimErrorBroadcastUnavailable".localized
        }
    }
}

extension ClaimProofResponse {
    /// Checks the service's echoes against the claim this device signed, and
    /// returns the broadcast tx hash. A mismatch means the service proved or
    /// broadcast a different claim than the one signed. Mirrors
    /// `generateClaimProof` in vultisig-sdk.
    func validate(against request: ClaimProofRequest) throws -> String {
        let expectedText = QBTCClaimMessage.text(
            chainId: request.chainId,
            bitcoinAddress: request.bitcoinAddress,
            qbtcAddress: request.claimerAddress
        )
        let echoes: [(echoed: String?, expected: String)] = [
            (messageText, expectedText),
            (bitcoinAddress, request.bitcoinAddress),
            (claimerAddress, request.claimerAddress)
        ]
        guard echoes.allSatisfy({ $0.echoed == nil || $0.echoed == $0.expected }) else {
            throw ClaimProofResponseError.mismatch
        }
        // The echo drops `vout`, so compare the set of transactions spent.
        if let utxos {
            let echoedTxids = Set(utxos.map { $0.txid.lowercased() })
            guard echoedTxids == Set(request.utxos.map { $0.txid.lowercased() }) else {
                throw ClaimProofResponseError.mismatch
            }
        }
        guard let txHash, txHash.utf8.count == 64, BitcoinSignedMessage.isASCIIHex(txHash) else {
            throw ClaimProofResponseError.invalidTxHash
        }
        return txHash
    }
}

/// Response from `GET /health`. Both fields must be `"healthy"` and
/// `true` respectively for the service to be considered usable.
struct ProofServiceHealth: Codable, Equatable {
    let status: String
    let setupLoaded: Bool

    enum CodingKeys: String, CodingKey {
        case status
        case setupLoaded = "setup_loaded"
    }

    var isHealthy: Bool {
        status.lowercased() == "healthy" && setupLoaded
    }
}
