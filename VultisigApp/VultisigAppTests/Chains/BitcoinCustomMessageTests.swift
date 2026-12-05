//
//  BitcoinCustomMessageTests.swift
//  VultisigApp
//

@testable import VultisigApp
import XCTest

/// Bitcoin dApp `signMessage` co-signing (vultisig-windows#5235). The
/// extension wraps the dApp's text in the BIP-137 `Bitcoin Signed Message:\n`
/// envelope and signs its double SHA-256. A Secure Vault iPhone acting as
/// co-signer must derive the identical digest, or the ceremony never finds
/// the setup message. Expected digests are computed outside Swift with
/// `hashlib.sha256(hashlib.sha256(envelope).digest())`.
final class BitcoinCustomMessageTests: XCTestCase {
    /// The envelope around "Hello, Bitcoin!", as the extension ships it.
    private static let envelopeHex = "0x18426974636f696e205369676e6564204d6573736167653a0a0f48656c6c6f2c20426974636f696e21"

    private func makePayload(method: String = "signMessage", message: String, chain: String = "Bitcoin") -> CustomMessagePayload {
        CustomMessagePayload(
            method: method,
            message: message,
            vaultPublicKeyECDSA: "",
            vaultLocalPartyID: "",
            chain: chain
        )
    }

    func testEnvelopeIsSignedAsDoubleSHA256() {
        XCTAssertEqual(
            makePayload(message: Self.envelopeHex).keysignMessages,
            ["d679b914285eb193449e2d5ead826522d92bcf4cfcfe3dc24da415bfbdd89464"]
        )
    }

    func testDigestIgnoresMethodAndChainCase() {
        for (method, chain) in [("personal_sign", "Bitcoin"), ("eth_signTypedData_v4", "bitcoin"), ("sign_message", "BITCOIN")] {
            XCTAssertEqual(
                makePayload(method: method, message: Self.envelopeHex, chain: chain).keysignMessages,
                ["d679b914285eb193449e2d5ead826522d92bcf4cfcfe3dc24da415bfbdd89464"],
                "\(method) / \(chain)"
            )
        }
    }

    func testWellFormedEnvelopeIsSignable() {
        XCTAssertNoThrow(try makePayload(message: Self.envelopeHex).validateEVMSignable())
    }

    func testPayloadWithoutEnvelopeIsRefused() {
        // A bare 32-byte value could be a transaction sighash.
        let refused = [
            "0x" + String(repeating: "ab", count: 32),
            "Hello, Bitcoin!",
            Self.envelopeHex + "00"
        ]
        for message in refused {
            XCTAssertThrowsError(try makePayload(message: message).validateEVMSignable(), message)
        }
    }

    func testOtherUTXOChainsStayRefused() {
        for chain in ["Litecoin", "Dogecoin", "Zcash"] {
            XCTAssertThrowsError(try makePayload(message: Self.envelopeHex, chain: chain).validateEVMSignable(), chain)
        }
    }
}
