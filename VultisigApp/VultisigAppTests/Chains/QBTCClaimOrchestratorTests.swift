//
//  QBTCClaimOrchestratorTests.swift
//  VultisigAppTests
//
//  Phase-machine + error-propagation tests for the orchestrator. The
//  TSS round and proof service are stubbed via the closure-shaped DI on
//  QBTCClaimOrchestrator. The actual MPC session bootstrap is covered
//  by manual end-to-end testing per task §14.3.
//
//  Post-qbtc#158: the orchestrator runs one BTC ECDSA MPC round and
//  POSTs `/prove` with `broadcast: true`; the proof service signs and
//  broadcasts `MsgClaimWithProof` with its own key. The BTC round signs
//  the BIP-137 claim digest and the request carries the compact signature.
//

import Combine
@testable import VultisigApp
import XCTest

@MainActor
final class QBTCClaimOrchestratorTests: XCTestCase {
    // MARK: - Fixtures

    /// secp256k1 generator point, valid 33-byte compressed pubkey.
    static let btcCompressedPubkeyHex =
        "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
    /// 32 bytes. Stand-in for an ML-DSA-65 pubkey (real ones are 1952 B;
    /// size doesn't matter for these tests).
    static let mldsaPubkeyHex = String(repeating: "ab", count: 32)

    nonisolated static let btcAddress = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa" // P2PKH
    nonisolated static let qbtcAddress = "qbtc1abc"

    static let utxos = [
        ClaimableUtxo(txid: String(repeating: "aa", count: 32), vout: 0, amount: 60_000, blockHeight: nil),
        ClaimableUtxo(txid: String(repeating: "bb", count: 32), vout: 1, amount: 40_000, blockHeight: nil)
    ]

    /// A valid DKLS round result: 24-byte `r` (left-padded to 32 in the
    /// compact signature), 32-byte `s`, recovery ID 1.
    nonisolated static let roundResult = QBTCClaimBtcRoundResult(
        rHex: String(repeating: "01", count: 24),
        sHex: String(repeating: "02", count: 32),
        recoveryID: "01"
    )

    /// The orchestrator validates that the proof service's echoes name the
    /// claim it signed, so the mock response echoes those exact values back.
    /// Under the post-#158 flow the service-side broadcast returns a
    /// `tx_hash`; default to a populated hash so the orchestrator transitions
    /// to `.done`. Pass `txHash: nil` to simulate
    /// `BROADCAST_NOT_CONFIGURED`-style misconfiguration.
    nonisolated static let mockServiceTxHash = String(repeating: "AB", count: 32)

    static func makeProofResponse(
        messageText: String? = QBTCClaimMessage.text(
            chainId: QBTCClaimConfig.chainId,
            bitcoinAddress: btcAddress,
            qbtcAddress: qbtcAddress
        ),
        txHash: String? = mockServiceTxHash
    ) -> ClaimProofResponse {
        ClaimProofResponse(
            proof: String(repeating: "ff", count: 200),
            pubKeyHashSha256: String(repeating: "cc", count: 32),
            messageText: messageText,
            bitcoinAddress: btcAddress,
            utxos: utxos.map(ClaimProofUtxoRef.init),
            claimerAddress: qbtcAddress,
            txHash: txHash
        )
    }

    static func makeRunInput() -> QBTCClaimRunInput {
        let btcAsset = CoinMeta(
            chain: .bitcoin,
            ticker: "BTC",
            logo: "btc",
            decimals: 8,
            priceProviderId: "bitcoin",
            contractAddress: "",
            isNativeToken: true
        )
        let qbtcAsset = CoinMeta(
            chain: .qbtc,
            ticker: "QBTC",
            logo: "qbtc",
            decimals: 8,
            priceProviderId: "qbtc",
            contractAddress: "",
            isNativeToken: true
        )
        return QBTCClaimRunInput(
            vault: Vault(name: "TestVault"),
            btcCoin: Coin(asset: btcAsset, address: btcAddress, hexPublicKey: btcCompressedPubkeyHex),
            qbtcCoin: Coin(asset: qbtcAsset, address: qbtcAddress, hexPublicKey: mldsaPubkeyHex),
            utxos: utxos,
            fastVaultPassword: "hunter2"
        )
    }

    // MARK: - Happy path

    func testRunHappyPathTransitionsThroughAllPhases() async throws {
        let orchestrator = makeOrchestrator(
            generateProof: { _ in Self.makeProofResponse() },
            runBtcRound: { _ in
                Self.roundResult
            }
        )

        var observed: [String] = []
        let cancellable = orchestrator.$phase.sink { observed.append(phaseName($0)) }

        await orchestrator.run(Self.makeRunInput())
        cancellable.cancel()

        // Final state is .done with the service-returned tx hash, uppercased.
        guard case .done(let result) = orchestrator.phase else {
            return XCTFail("expected .done, got \(orchestrator.phase)")
        }
        XCTAssertEqual(result.totalSatsClaimed, 100_000)
        XCTAssertEqual(result.txHashHex, Self.mockServiceTxHash.uppercased())

        // Phase transitions in order. The sink fires on subscribe with
        // the current value (.idle), then again on each `phase = ...`.
        XCTAssertEqual(
            observed,
            ["idle", "signingBTC", "generatingProofAndBroadcasting", "done"]
        )
    }

    // MARK: - Round runner receives expected inputs

    func testBtcRoundReceivesComputedMessageHash() async throws {
        let captured = Captured<QBTCClaimBtcRoundInput>()

        let orchestrator = makeOrchestrator(
            generateProof: { _ in Self.makeProofResponse() },
            runBtcRound: { input in
                await captured.set(input)
                return Self.roundResult
            }
        )

        await orchestrator.run(Self.makeRunInput())

        let captured1 = await captured.get()
        let input = try XCTUnwrap(captured1)
        XCTAssertEqual(input.btcCoin.address, Self.btcAddress)
        XCTAssertEqual(input.fastVaultPassword, "hunter2")
        XCTAssertEqual(
            input.messageHashHex,
            try QBTCClaimMessage.digest(
                chainId: QBTCClaimConfig.chainId,
                bitcoinAddress: Self.btcAddress,
                qbtcAddress: Self.qbtcAddress
            ).toHexString(),
            "the BTC round signs the BIP-137 claim digest"
        )
    }

    func testProofRequestCarriesCompactSignatureAndClaimedAddress() async throws {
        let captured = Captured<ClaimProofRequest>()

        let orchestrator = makeOrchestrator(
            generateProof: { req in
                await captured.set(req)
                return Self.makeProofResponse()
            },
            runBtcRound: { _ in Self.roundResult }
        )

        await orchestrator.run(Self.makeRunInput())

        let captured1 = await captured.get()
        let request = try XCTUnwrap(captured1)
        let signature = try XCTUnwrap(Data(base64Encoded: request.signature))
        XCTAssertEqual(signature.count, 65)
        XCTAssertEqual(signature.first, 32, "P2PKH header is 31 + recovery ID")
        XCTAssertEqual(signature.subdata(in: 1..<33).toHexString(), String(repeating: "00", count: 8) + String(repeating: "01", count: 24))
        XCTAssertEqual(signature.subdata(in: 33..<65).toHexString(), String(repeating: "02", count: 32))
        XCTAssertEqual(request.bitcoinAddress, Self.btcAddress)
        XCTAssertEqual(request.claimerAddress, Self.qbtcAddress)
    }

    func testProofRequestHasBroadcastFlagSet() async throws {
        let captured = Captured<ClaimProofRequest>()

        let orchestrator = makeOrchestrator(
            generateProof: { req in
                await captured.set(req)
                return Self.makeProofResponse()
            },
            runBtcRound: { _ in
                Self.roundResult
            }
        )

        await orchestrator.run(Self.makeRunInput())

        let captured1 = await captured.get()
        let request = try XCTUnwrap(captured1)
        XCTAssertTrue(request.broadcast, "orchestrator must request service-side broadcast (#158)")
    }

    // MARK: - Error propagation

    func testBtcRoundFailureSurfacesAsFailedPhase() async {
        struct BtcSignError: Error {}

        let orchestrator = makeOrchestrator(
            generateProof: { _ in XCTFail("should not reach proof"); throw CancellationError() },
            runBtcRound: { _ in throw BtcSignError() }
        )

        await orchestrator.run(Self.makeRunInput())
        guard case .failed = orchestrator.phase else {
            return XCTFail("expected .failed, got \(orchestrator.phase)")
        }
    }

    func testProofEchoMismatchSurfacesAsFailedPhase() async {
        // Proof service echoes a claim message that names a different
        // destination — orchestrator must abort before treating the
        // service's broadcast as authoritative.
        let tamperedResponse = Self.makeProofResponse(
            messageText: QBTCClaimMessage.text(
                chainId: QBTCClaimConfig.chainId,
                bitcoinAddress: Self.btcAddress,
                qbtcAddress: "qbtc1attacker"
            )
        )

        let orchestrator = makeOrchestrator(
            generateProof: { _ in tamperedResponse },
            runBtcRound: { _ in Self.roundResult }
        )

        await orchestrator.run(Self.makeRunInput())
        guard case .failed = orchestrator.phase else {
            return XCTFail("expected .failed for proof echo mismatch, got \(orchestrator.phase)")
        }
    }

    func testMissingTxHashSurfacesAsFailedPhase() async {
        // Service returned a proof but no tx_hash — broadcast either
        // wasn't configured or failed. Orchestrator must fail loudly;
        // there is no fallback path.
        let orchestrator = makeOrchestrator(
            generateProof: { _ in Self.makeProofResponse(txHash: nil) },
            runBtcRound: { _ in
                Self.roundResult
            }
        )

        await orchestrator.run(Self.makeRunInput())
        guard case .failed = orchestrator.phase else {
            return XCTFail("expected .failed when tx_hash is nil, got \(orchestrator.phase)")
        }
    }

    func testProofServiceFailureSurfacesAsFailedPhase() async {
        struct ProofError: Error {}

        let orchestrator = makeOrchestrator(
            generateProof: { _ in throw ProofError() },
            runBtcRound: { _ in
                Self.roundResult
            }
        )

        await orchestrator.run(Self.makeRunInput())
        guard case .failed = orchestrator.phase else {
            return XCTFail("expected .failed, got \(orchestrator.phase)")
        }
    }

    func testUnclaimableAddressTypeShortCircuits() async {
        let btcAsset = CoinMeta(
            chain: .bitcoin, ticker: "BTC", logo: "btc",
            decimals: 8, priceProviderId: "bitcoin",
            contractAddress: "", isNativeToken: true
        )
        let p2sh = QBTCClaimRunInput(
            vault: Vault(name: "TestVault"),
            btcCoin: Coin(asset: btcAsset, address: "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy", hexPublicKey: Self.btcCompressedPubkeyHex),
            qbtcCoin: Self.makeRunInput().qbtcCoin,
            utxos: Self.utxos,
            fastVaultPassword: "x"
        )

        let orchestrator = makeOrchestrator(
            generateProof: { _ in XCTFail("should not call"); throw CancellationError() },
            runBtcRound: { _ in XCTFail("should not call"); throw CancellationError() }
        )

        await orchestrator.run(p2sh)
        guard case .failed = orchestrator.phase else {
            return XCTFail("expected .failed for a P2SH address, got \(orchestrator.phase)")
        }
    }

    // MARK: - Reset

    func testResetReturnsToIdle() async {
        let orchestrator = makeOrchestrator(
            generateProof: { _ in throw CancellationError() },
            runBtcRound: { _ in throw CancellationError() }
        )
        await orchestrator.run(Self.makeRunInput())
        guard case .failed = orchestrator.phase else {
            return XCTFail("setup expected .failed")
        }
        orchestrator.reset()
        XCTAssertEqual(orchestrator.phase, .idle)
    }

    // MARK: - Helpers

    private func makeOrchestrator(
        generateProof: @escaping QBTCClaimOrchestrator.GenerateProof,
        runBtcRound: @escaping QBTCClaimOrchestrator.RunBtcRound,
        pushTxHash: QBTCClaimOrchestrator.PushTxHash? = nil
    ) -> QBTCClaimOrchestrator {
        QBTCClaimOrchestrator(
            generateProof: generateProof,
            runBtcRound: runBtcRound,
            pushTxHash: pushTxHash
        )
    }

    // MARK: - Tx-hash propagation

    func testPushTxHashIsCalledWithBroadcastResult() async throws {
        let captured = Captured<(String, UInt64)>()

        let orchestrator = makeOrchestrator(
            generateProof: { _ in Self.makeProofResponse() },
            runBtcRound: { _ in
                Self.roundResult
            },
            pushTxHash: { txHash, totalSats in
                await captured.set((txHash, totalSats))
            }
        )

        await orchestrator.run(Self.makeRunInput())

        // The push is detached so the orchestrator's run() may return
        // before it runs — give the Task a beat to fire.
        try await Task.sleep(nanoseconds: 100_000_000)

        guard let value = await captured.get() else {
            return XCTFail("pushTxHash was never invoked")
        }
        XCTAssertEqual(value.0, Self.mockServiceTxHash.uppercased())
        XCTAssertEqual(value.1, 100_000)
    }
}

// MARK: - Tiny test helpers

private func phaseName(_ phase: QBTCClaimPhase) -> String {
    switch phase {
    case .idle: return "idle"
    case .signingBTC: return "signingBTC"
    case .generatingProofAndBroadcasting: return "generatingProofAndBroadcasting"
    case .done: return "done"
    case .failed: return "failed"
    }
}

/// Captures a value asynchronously written from a closure and read back
/// from the test body. Actor-isolated to satisfy `Sendable` requirements
/// on `@escaping` closures.
private actor Captured<T: Sendable> {
    private var stored: T?
    func set(_ newValue: T) { stored = newValue }
    func get() -> T? { stored }
}
