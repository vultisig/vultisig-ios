//
//  BitcoinSignedMessageTests.swift
//  VultisigAppTests
//
//  BIP-137 envelope, digest and compact-signature encoding. Vectors match
//  `computeClaimHashes.test.ts` in vultisig-sdk and Bitcoin Core's
//  `test/functional/rpc_signmessagewithprivkey.py`.
//

@testable import VultisigApp
import WalletCore
import XCTest

final class BitcoinSignedMessageTests: XCTestCase {
    /// Bitcoin Core's `signmessagewithprivkey` vector for "This is just a test
    /// message" (also pinned by btcq-org/qbtc `bip137_vectors.json`). The
    /// signature recovers 03c150061989643d77162902b725409087959f15914649d4f06b6cc3f8c87bb238
    /// over this digest; it is a compressed P2PKH signature with recovery ID 1.
    private enum CoreVector {
        static let message = "This is just a test message"
        static let digestHex = "0fcc896d51b842ea407bb1ec0eeb6d0ba46d1109037821a8f6c2737767ab1a1c"
        static let signatureBase64 = "INbVnW4e6PeRmsv2Qgu8NuopvrVjkcxob+sX8OcZG0SALhWybUjzMLPdAsXI46YZGb0KQTRii+wWIQzRpG/U+S0="
        static let rHex = "d6d59d6e1ee8f7919acbf6420bbc36ea29beb56391cc686feb17f0e7191b4480"
        static let sHex = "2e15b26d48f330b3dd02c5c8e3a61919bd0a4134628bec16210cd1a46fd4f92d"
    }

    // MARK: - Digest

    func testDigestMatchesBitcoinCoreVector() throws {
        XCTAssertEqual(try BitcoinSignedMessage.digest(of: Data(CoreVector.message.utf8)).hexString, CoreVector.digestHex)
    }

    func testDigestMatchesHandBuiltPreimages() throws {
        let cases: [(String, String)] = [
            ("", "80e795d4a4caadd7047af389d9f7f220562feb6196032e2131e10563352c4bcc"),
            (String(repeating: "x", count: 252), "4fd331b1e0976fe18ab0c07291658a145348566470925ac3b47568e4d01b5ee5"),
            (String(repeating: "x", count: 253), "fd004912e3def0dcafc8ac1ac391c296b945f9eba52adb9b39b7f88d7f3b67d1"),
            (String(repeating: "x", count: 300), "cfaa374801123c07586b32d81c6a355bb6c2b2fe3c0564c8a91c0edbc6bafdc3"),
            ("Virès is Numéris", "af3d51b82a6694d76af5b49401d6f824d66cfce6f96213e606e7da95fe675f25")
        ]
        for (text, expected) in cases {
            XCTAssertEqual(try BitcoinSignedMessage.digest(of: Data(text.utf8)).hexString, expected, "text length \(text.utf8.count)")
        }
    }

    func testEnvelopeUsesCompactSizeLengths() throws {
        let magic = "18426974636f696e205369676e6564204d6573736167653a0a"
        XCTAssertEqual(try BitcoinSignedMessage.envelope(of: Data()).hexString, magic + "00")
        XCTAssertTrue(try BitcoinSignedMessage.envelope(of: Data(repeating: 0x78, count: 252)).hexString.hasPrefix(magic + "fc78"))
        XCTAssertTrue(try BitcoinSignedMessage.envelope(of: Data(repeating: 0x78, count: 253)).hexString.hasPrefix(magic + "fdfd00"))
        XCTAssertTrue(try BitcoinSignedMessage.envelope(of: Data(repeating: 0x78, count: 300)).hexString.hasPrefix(magic + "fd2c01"))
    }

    // MARK: - Unwrap

    func testUnwrapReturnsMessageOfWellFormedEnvelope() throws {
        for length in [0, 5, 252, 253, 300] {
            let message = Data(repeating: 0x61, count: length)
            XCTAssertEqual(BitcoinSignedMessage.unwrap(try BitcoinSignedMessage.envelope(of: message)), message)
        }
    }

    func testUnwrapRejectsMalformedEnvelopes() throws {
        let envelope = try BitcoinSignedMessage.envelope(of: Data("hello".utf8))
        XCTAssertNil(BitcoinSignedMessage.unwrap(Data("hello".utf8)), "raw bytes carry no signing domain")
        XCTAssertNil(BitcoinSignedMessage.unwrap(envelope.dropLast()), "length must match the bytes that follow")
        XCTAssertNil(BitcoinSignedMessage.unwrap(envelope + Data([0x00])), "trailing bytes are not part of the message")
        // Non-minimal CompactSize: 5 encoded as 0xfd 0x05 0x00.
        let prefix = envelope.prefix(25)
        XCTAssertNil(BitcoinSignedMessage.unwrap(prefix + Data([0xfd, 0x05, 0x00]) + Data("hello".utf8)))
    }

    // MARK: - Compact signature

    func testCompactSignatureReproducesBitcoinCoreSignature() throws {
        let signature = try BitcoinSignedMessage.compactSignature(
            rHex: CoreVector.rHex,
            sHex: CoreVector.sHex,
            recoveryID: "01",
            kind: .p2pkh
        )
        XCTAssertEqual(signature.base64EncodedString(), CoreVector.signatureBase64)
    }

    func testCompactSignatureHeaderEncodesAddressKindAndRecoveryID() throws {
        let r = String(repeating: "11", count: 32)
        let s = String(repeating: "22", count: 32)
        XCTAssertEqual(try BitcoinSignedMessage.compactSignature(rHex: r, sHex: s, recoveryID: "00", kind: .p2pkh).first, 31)
        XCTAssertEqual(try BitcoinSignedMessage.compactSignature(rHex: r, sHex: s, recoveryID: "03", kind: .p2pkh).first, 34)
        XCTAssertEqual(try BitcoinSignedMessage.compactSignature(rHex: r, sHex: s, recoveryID: "00", kind: .p2wpkh).first, 39)
        XCTAssertEqual(try BitcoinSignedMessage.compactSignature(rHex: r, sHex: s, recoveryID: "1", kind: .p2wpkh).first, 40)
    }

    func testCompactSignatureLeftPadsShortScalars() throws {
        let signature = try BitcoinSignedMessage.compactSignature(rHex: "1", sHex: "abc", recoveryID: "00", kind: .p2wpkh)
        XCTAssertEqual(signature.count, 65)
        XCTAssertEqual(signature.subdata(in: 1..<33).hexString, String(repeating: "0", count: 63) + "1")
        XCTAssertEqual(signature.subdata(in: 33..<65).hexString, String(repeating: "0", count: 61) + "abc")
    }

    func testCompactSignatureRejectsInvalidInput() {
        let valid = String(repeating: "11", count: 32)
        let order = "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141"
        let invalid: [(r: String, s: String, recoveryID: String)] = [
            (valid, valid, "04"),
            (valid, valid, ""),
            (valid, valid, "zz"),
            (valid, valid, "+1"),
            ("0", valid, "00"),
            (valid, order, "00"),
            (valid + "00", valid, "00"),
            ("xyz", valid, "00")
        ]
        for input in invalid {
            XCTAssertThrowsError(
                try BitcoinSignedMessage.compactSignature(rHex: input.r, sHex: input.s, recoveryID: input.recoveryID, kind: .p2pkh),
                "r=\(input.r) s=\(input.s) recoveryID=\(input.recoveryID)"
            )
        }
    }
}
