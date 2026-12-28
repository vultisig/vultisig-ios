//
//  QBTCProofServiceTests.swift
//  VultisigAppTests
//
//  Wire-format parity tests for the QBTC proof service client.
//  Mirrors vultisig-sdk/.../proofService.ts: confirms JSON keys are
//  snake_case (the prover doesn't accept camelCase), that the request
//  carries the compact BIP-137 signature, and that the response's echoes
//  must name the signed claim.
//

@testable import VultisigApp
import XCTest

final class QBTCProofServiceTests: XCTestCase {
    private static let bitcoinAddress = "bc1qatknmeca5p0fy5decdj5704hf7prt47e0e7e9n"
    private static let claimerAddress = "qbtc1abc"
    private static let txHash = String(repeating: "ee", count: 32)
    private static let compactSignature = Data([0x1f] + [UInt8](repeating: 0xaa, count: 64))

    private static func makeRequest(
        utxos: [ClaimableUtxo] = [ClaimableUtxo(txid: String(repeating: "aa", count: 32), vout: 5, amount: 10, blockHeight: nil)]
    ) -> ClaimProofRequest {
        ClaimProofRequest(
            compactSignature: compactSignature,
            bitcoinAddress: bitcoinAddress,
            utxos: utxos,
            claimerAddress: claimerAddress,
            chainId: QBTCClaimConfig.chainId
        )
    }

    private static func makeResponse(
        messageText: String? = QBTCClaimMessage.text(
            chainId: QBTCClaimConfig.chainId,
            bitcoinAddress: bitcoinAddress,
            qbtcAddress: claimerAddress
        ),
        bitcoinAddress: String? = bitcoinAddress,
        claimerAddress: String? = claimerAddress,
        txHash: String? = txHash
    ) -> ClaimProofResponse {
        ClaimProofResponse(
            proof: String(repeating: "ab", count: 120),
            pubKeyHashSha256: String(repeating: "cc", count: 32),
            messageText: messageText,
            bitcoinAddress: bitcoinAddress,
            utxos: [ClaimProofUtxoRef(txid: String(repeating: "aa", count: 32), vout: 5)],
            claimerAddress: claimerAddress,
            txHash: txHash
        )
    }

    // MARK: - ClaimProofRequest convenience init

    func testRequestInitEncodesCompactSignatureAsBase64() {
        let request = Self.makeRequest()
        XCTAssertEqual(Data(base64Encoded: request.signature), Self.compactSignature)
        XCTAssertEqual(request.bitcoinAddress, Self.bitcoinAddress)
        XCTAssertTrue(request.broadcast, "post-#158 the proof service broadcasts by default")
    }

    func testRequestInitMapsClaimableUtxosToProofUtxoRefs() {
        let utxos = [
            ClaimableUtxo(txid: String(repeating: "aa", count: 32), vout: 0, amount: 1, blockHeight: nil),
            ClaimableUtxo(txid: String(repeating: "bb", count: 32), vout: 7, amount: 2, blockHeight: nil)
        ]
        let request = Self.makeRequest(utxos: utxos)

        XCTAssertEqual(request.utxos.count, 2)
        XCTAssertEqual(request.utxos[0].txid, utxos[0].txid)
        XCTAssertEqual(request.utxos[0].vout, 0)
        XCTAssertEqual(request.utxos[1].txid, utxos[1].txid)
        XCTAssertEqual(request.utxos[1].vout, 7)
    }

    // MARK: - JSON encoding (snake_case parity with the prover)

    func testRequestEncodesUsingSnakeCaseKeys() throws {
        let data = try JSONEncoder().encode(Self.makeRequest())
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Top-level keys MUST be snake_case — the prover does not accept
        // camelCase. The old `signature_r` / `signature_s` / `public_key`
        // fields are gone: the compact signature carries r, s and the
        // recovery header.
        XCTAssertEqual(Set(dict.keys), [
            "signature", "bitcoin_address",
            "utxos", "claimer_address", "chain_id", "broadcast"
        ])
        XCTAssertEqual(dict["signature"] as? String, Self.compactSignature.base64EncodedString())
        XCTAssertEqual(dict["bitcoin_address"] as? String, Self.bitcoinAddress)
        XCTAssertEqual(dict["broadcast"] as? Bool, true)

        // utxos[0] keys: txid + vout (no `amount` from ClaimableUtxo).
        let utxos = try XCTUnwrap(dict["utxos"] as? [[String: Any]])
        XCTAssertEqual(utxos.count, 1)
        XCTAssertEqual(Set(utxos[0].keys), ["txid", "vout"])

        XCTAssertEqual(dict["chain_id"] as? String, QBTCClaimConfig.chainId)
        XCTAssertEqual(dict["claimer_address"] as? String, Self.claimerAddress)
    }

    // MARK: - JSON decoding

    /// The new proof service echoes full UTXO outpoints.
    func testResponseDecodesFromSnakeCaseJSON() throws {
        let json = Data("""
        {
          "proof": "ff00",
          "pub_key_hash_sha256": "\(String(repeating: "ee", count: 32))",
          "message_text": "qbtc-claim-v1|qbtc-1|\(Self.bitcoinAddress)|qbtc1abc",
          "bitcoin_address": "\(Self.bitcoinAddress)",
          "utxos": [
            {"txid": "\(String(repeating: "aa", count: 32))", "vout": 0},
            {"txid": "\(String(repeating: "bb", count: 32))", "vout": 1}
          ],
          "claimer_address": "qbtc1abc",
          "tx_hash": "\(Self.txHash)"
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(ClaimProofResponse.self, from: json)
        XCTAssertEqual(decoded.proof, "ff00")
        XCTAssertEqual(decoded.pubKeyHashSha256?.count, 64)
        XCTAssertEqual(decoded.messageText, "qbtc-claim-v1|qbtc-1|\(Self.bitcoinAddress)|qbtc1abc")
        XCTAssertEqual(decoded.bitcoinAddress, Self.bitcoinAddress)
        XCTAssertEqual(decoded.utxos?.map(\.txid), [String(repeating: "aa", count: 32), String(repeating: "bb", count: 32)])
        XCTAssertEqual(decoded.claimerAddress, "qbtc1abc")
        XCTAssertEqual(decoded.txHash, Self.txHash)
    }

    func testResponseDecodesTxHashOnlyBroadcastShape() throws {
        let json = Data(#"{"tx_hash":"\#(Self.txHash)"}"#.utf8)
        let decoded = try JSONDecoder().decode(ClaimProofResponse.self, from: json)
        XCTAssertEqual(decoded, ClaimProofResponse(txHash: Self.txHash))
    }

    // MARK: - Response validation

    func testValidateReturnsTxHashWhenEchoesMatch() throws {
        XCTAssertEqual(try Self.makeResponse().validate(against: Self.makeRequest()), Self.txHash)
    }

    func testValidateAcceptsTxHashOnlyResponse() throws {
        let response = ClaimProofResponse(txHash: Self.txHash)
        XCTAssertEqual(try response.validate(against: Self.makeRequest()), Self.txHash)
    }

    func testValidateRejectsEchoesOfADifferentClaim() {
        let tampered = [
            Self.makeResponse(messageText: "qbtc-claim-v1|qbtc-1|\(Self.bitcoinAddress)|qbtc1attacker"),
            Self.makeResponse(bitcoinAddress: "1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"),
            Self.makeResponse(claimerAddress: "qbtc1attacker")
        ]
        for response in tampered {
            XCTAssertThrowsError(try response.validate(against: Self.makeRequest())) { error in
                XCTAssertEqual(error as? ClaimProofResponseError, .mismatch)
            }
        }
    }

    func testValidateRejectsUtxoEchoOfOtherTransactions() {
        let response = ClaimProofResponse(
            utxos: [ClaimProofUtxoRef(txid: String(repeating: "bb", count: 32), vout: 5)],
            txHash: Self.txHash
        )
        XCTAssertThrowsError(try response.validate(against: Self.makeRequest())) { error in
            XCTAssertEqual(error as? ClaimProofResponseError, .mismatch)
        }
    }

    func testValidateRejectsWrongOutputIndex() {
        let response = ClaimProofResponse(
            utxos: [ClaimProofUtxoRef(txid: String(repeating: "aa", count: 32), vout: 6)],
            txHash: Self.txHash
        )
        XCTAssertThrowsError(try response.validate(against: Self.makeRequest()))
    }

    func testValidateAcceptsUtxoEchoInAnyCaseAndOrder() throws {
        let utxos = [
            ClaimableUtxo(txid: String(repeating: "aa", count: 32), vout: 0, amount: 1, blockHeight: nil),
            ClaimableUtxo(txid: String(repeating: "bb", count: 32), vout: 1, amount: 2, blockHeight: nil)
        ]
        let response = ClaimProofResponse(
            utxos: [
                ClaimProofUtxoRef(txid: String(repeating: "BB", count: 32), vout: 1),
                ClaimProofUtxoRef(txid: String(repeating: "aa", count: 32), vout: 0)
            ],
            txHash: Self.txHash
        )
        XCTAssertEqual(try response.validate(against: Self.makeRequest(utxos: utxos)), Self.txHash)
    }

    func testValidateRejectsMissingOrMalformedTxHash() {
        let txHashes: [String?] = [nil, "", "zz", String(repeating: "e", count: 63)]
        for txHash in txHashes {
            XCTAssertThrowsError(try Self.makeResponse(txHash: txHash).validate(against: Self.makeRequest())) { error in
                XCTAssertEqual(error as? ClaimProofResponseError, .invalidTxHash)
            }
        }
    }

    func testHealthDecodesAndReportsHealthy() throws {
        let json = #"{"status":"healthy","setup_loaded":true}"#.data(using: .utf8)!
        let health = try JSONDecoder().decode(ProofServiceHealth.self, from: json)
        XCTAssertEqual(health.status, "healthy")
        XCTAssertTrue(health.setupLoaded)
        XCTAssertTrue(health.isHealthy)
    }

    func testHealthIsHealthyRequiresBothStatusAndSetupLoaded() throws {
        let degraded = try JSONDecoder().decode(
            ProofServiceHealth.self,
            from: #"{"status":"degraded","setup_loaded":true}"#.data(using: .utf8)!
        )
        XCTAssertFalse(degraded.isHealthy)

        let setupNotLoaded = try JSONDecoder().decode(
            ProofServiceHealth.self,
            from: #"{"status":"healthy","setup_loaded":false}"#.data(using: .utf8)!
        )
        XCTAssertFalse(setupNotLoaded.isHealthy)
    }

    // MARK: - TargetType wiring

    func testTargetTypeHealthIsGet() {
        let target: TargetType = QBTCProofServiceAPI.health
        XCTAssertEqual(target.method, .get)
        XCTAssertEqual(target.path, "/health")
        XCTAssertEqual(target.baseURL.absoluteString, Endpoint.qbtcProofServiceBaseURL)
    }

    func testTargetTypeProveIsPostWithLongTimeout() {
        let target: TargetType = QBTCProofServiceAPI.prove(Self.makeRequest())
        XCTAssertEqual(target.method, .post)
        XCTAssertEqual(target.path, "/prove")
        // The proof step can take up to 5 minutes — easy to forget to bump the timeout.
        XCTAssertEqual(target.timeoutInterval, 300)
    }
}
