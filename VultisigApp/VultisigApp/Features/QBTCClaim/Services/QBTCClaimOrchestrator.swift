//
//  QBTCClaimOrchestrator.swift
//  VultisigApp
//
//  Drives the QBTC claim flow as an inline state machine on a single
//  screen.
//
//  Post-qbtc#158 (proof-service service-side broadcast):
//    BTC ECDSA MPC round → POST /prove (broadcast=true) → done.
//
//  The BTC round signs the BIP-137 claim message (`QBTCClaimMessage`). The
//  proof service signs `MsgClaimWithProof` with its own key and broadcasts
//  it; iOS no longer runs an MLDSA TSS round, builds a
//  cosmos `SignDoc` / `AuthInfo` / `TxRaw`, or hits the Tendermint RPC.
//

import Foundation
import OSLog
import WalletCore

// MARK: - Round runner protocol (production + test seam)

/// Inputs the orchestrator hands to the BTC ECDSA round runner.
struct QBTCClaimBtcRoundInput {
    let vault: Vault
    let btcCoin: Coin
    let messageHashHex: String
    let fastVaultPassword: String
}

/// Result of the BTC round — `(r, s)` and the recovery ID from the TSS
/// signature in hex, ready to encode as a BIP-137 compact signature.
struct QBTCClaimBtcRoundResult: Equatable {
    let rHex: String
    let sHex: String
    let recoveryID: String
}

// MARK: - Orchestrator

@MainActor
final class QBTCClaimOrchestrator: ObservableObject {
    @Published private(set) var phase: QBTCClaimPhase = .idle

    // Closure-shaped DI for testability. The production initializer
    // wires real services; tests inject mocks.
    typealias GenerateProof = (ClaimProofRequest) async throws -> ClaimProofResponse
    typealias RunBtcRound = (QBTCClaimBtcRoundInput) async throws -> QBTCClaimBtcRoundResult
    /// Fire-and-forget hook to push the broadcast tx hash + claim total
    /// to the peer device after the proof service returns. Used by the
    /// SecureVault path; FastVault leaves this `nil` (no peer to notify).
    typealias PushTxHash = (_ txHash: String, _ totalSats: UInt64) async throws -> Void

    private let generateProof: GenerateProof
    private let runBtcRound: RunBtcRound
    private let pushTxHash: PushTxHash?

    private let logger = Log.qbtc.other

    init(
        generateProof: @escaping GenerateProof,
        runBtcRound: @escaping RunBtcRound,
        pushTxHash: PushTxHash? = nil
    ) {
        self.generateProof = generateProof
        self.runBtcRound = runBtcRound
        self.pushTxHash = pushTxHash
    }

    /// Resets to `.idle`. Call when the user dismisses an error and
    /// returns to UTXO selection.
    func reset() {
        phase = .idle
    }

    /// Drives the full claim flow. Mutates `phase` as it progresses.
    /// On any error transitions to `.failed(message)` and returns;
    /// the screen is responsible for letting the user retry.
    func run(_ input: QBTCClaimRunInput) async {
        do {
            try await runInternal(input)
        } catch is CancellationError {
            logger.info("Claim run cancelled")
            phase = .failed("qbtcClaimCancelled".localized)
        } catch {
            logger.error("Claim failed: \(error.localizedDescription)")
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - Internal run

    private func runInternal(_ input: QBTCClaimRunInput) async throws {
        // Both addresses come from the vault's own coins, so a co-signer
        // derives the identical digest. Cheap; fail fast on an address type
        // the chain can't verify before we touch the network.
        let bitcoinAddress = input.btcCoin.address
        let addressType = try BtcAddressType.detect(bitcoinAddress)
        guard let signatureKind = addressType.claimSignatureKind else {
            throw QBTCClaimMessageError.unsupportedAddressType(bitcoinAddress)
        }
        let messageHashHex = try QBTCClaimMessage.digest(
            chainId: QBTCClaimConfig.chainId,
            bitcoinAddress: bitcoinAddress,
            qbtcAddress: input.qbtcCoin.address
        ).toHexString()

        // Round 1 — BTC ECDSA (the only MPC round under post-#158 flow).
        phase = .signingBTC
        try Task.checkCancellation()
        let btcSig = try await runBtcRound(
            QBTCClaimBtcRoundInput(
                vault: input.vault,
                btcCoin: input.btcCoin,
                messageHashHex: messageHashHex,
                fastVaultPassword: input.fastVaultPassword
            )
        )
        let compactSignature = try BitcoinSignedMessage.compactSignature(
            rHex: btcSig.rHex,
            sHex: btcSig.sHex,
            recoveryID: btcSig.recoveryID,
            kind: signatureKind
        )

        // Generate proof + service-side broadcast in one round-trip
        // (qbtc proof-service #158). The service signs `MsgClaimWithProof`
        // with its own key, pays the fee, and returns the on-chain tx hash;
        // iOS no longer assembles or broadcasts a cosmos tx.
        // Budget: 5 min — proof generation dominates.
        phase = .generatingProofAndBroadcasting
        try Task.checkCancellation()
        let request = ClaimProofRequest(
            compactSignature: compactSignature,
            bitcoinAddress: bitcoinAddress,
            utxos: input.utxos,
            claimerAddress: input.qbtcCoin.address,
            chainId: QBTCClaimConfig.chainId,
            broadcast: true
        )
        let proof = try await generateProof(request)

        // The service's echoes must name the claim we signed, and a
        // broadcast must produce a tx hash. A missing hash means the service
        // rejected the broadcast (BROADCAST_NOT_CONFIGURED,
        // CHAIN_ID_MISMATCH) or the chain rejected the tx (BROADCAST_FAILED).
        // We don't fall back to a client-side build/broadcast — that path is
        // intentionally removed.
        let txHash = try proof.validate(against: request)

        let totalSats = input.utxos.reduce(UInt64(0)) { $0 + $1.amount }
        let uppercasedTxHash = txHash.uppercased()

        // Best-effort propagation to the peer device — the co-signer's
        // join driver polls the relay for this hash after DKLS so its
        // done screen renders the same status header + explorer link
        // as the initiator. Detached so the user's .done navigation
        // isn't gated on the relay round-trip.
        if let pushTxHash {
            Task { [logger] in
                do {
                    try await pushTxHash(uppercasedTxHash, totalSats)
                } catch {
                    logger.error("Failed to push tx hash to peer: \(error.localizedDescription)")
                }
            }
        }

        phase = .done(
            QBTCClaimRunResult(
                txHashHex: uppercasedTxHash,
                totalSatsClaimed: totalSats
            )
        )
    }
}
