//
//  QBTCClaimMessageTests.swift
//  VultisigAppTests
//
//  Byte-parity tests vs `computeClaimHashes.test.ts` in vultisig-sdk. If any
//  of these fail, the chain rejects the claim, or a co-signer derives a
//  different digest and the MPC round never produces a signature.
//

@testable import VultisigApp
import WalletCore
import XCTest

final class QBTCClaimMessageTests: XCTestCase {
    private let chainId = "qbtc-1"
    private let p2wpkhAddress = "bc1qatknmeca5p0fy5decdj5704hf7prt47e0e7e9n"
    private let p2pkhAddress = "1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"
    private let qbtcAddress = "qbtc1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqpz7s0q"

    // MARK: - Claim text

    func testTextJoinsVersionChainIdAndAddresses() {
        XCTAssertEqual(
            QBTCClaimMessage.text(chainId: "qbtc-1", bitcoinAddress: "bc1qexample", qbtcAddress: "qbtc1dest"),
            "qbtc-claim-v1|qbtc-1|bc1qexample|qbtc1dest"
        )
    }

    // MARK: - Digest

    func testDigestIsBIP137DigestOfClaimTextForP2WPKH() throws {
        let digest = try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: p2wpkhAddress, qbtcAddress: qbtcAddress)
        XCTAssertEqual(digest.hexString, "be1283b67da358e9439214e3aff4da3f80e5c0e64a80b33dddbd10deadd77aa1")
    }

    func testDigestIsBIP137DigestOfClaimTextForP2PKH() throws {
        let digest = try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: p2pkhAddress, qbtcAddress: qbtcAddress)
        XCTAssertEqual(digest.hexString, "2cb2150ba73b99b03101bfabd91fd75f761390369066a1ba359ddf63fda73e7b")
    }

    func testDigestBindsEveryField() throws {
        let base = try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: p2wpkhAddress, qbtcAddress: qbtcAddress)
        let variants = [
            try QBTCClaimMessage.digest(chainId: "other-chain-1", bitcoinAddress: p2wpkhAddress, qbtcAddress: qbtcAddress),
            try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: p2pkhAddress, qbtcAddress: qbtcAddress),
            try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: p2wpkhAddress, qbtcAddress: "qbtc1attacker"),
            try BitcoinSignedMessage.digest(of: Data([chainId, p2wpkhAddress, qbtcAddress].joined(separator: "|").utf8))
        ]
        for variant in variants {
            XCTAssertNotEqual(variant, base)
        }
    }

    func testDigestRejectsAddressTypesTheChainCannotVerify() {
        let unsupported = [
            "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy",
            "bc1qrp33g0q5c5txsp9arysrx4k6zdkfs4nce4xj0gdcccefvpysxf3qccfmv3",
            "bc1p5d7rjq7g6rdk2yhzks9smlaqtedr4dekq08ge8ztwac72sfr9rusxg3297"
        ]
        for address in unsupported {
            XCTAssertThrowsError(
                try QBTCClaimMessage.digest(chainId: chainId, bitcoinAddress: address, qbtcAddress: qbtcAddress)
            ) { error in
                XCTAssertEqual(error as? QBTCClaimMessageError, .unsupportedAddressType(address))
            }
        }
    }

    // MARK: - BtcAddressType

    func testDetectAddressTypes() throws {
        XCTAssertEqual(try BtcAddressType.detect("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"), .p2pkh)
        XCTAssertEqual(try BtcAddressType.detect("3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy"), .p2shP2wpkh)
        XCTAssertEqual(try BtcAddressType.detect("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"), .p2wpkh)
        XCTAssertEqual(try BtcAddressType.detect("bc1p5d7rjq7g6rdk2yhzks9smlaqtedr4dekq08ge8ztwac72sfr9rusxg3297"), .p2tr)
    }

    func testOnlyP2PKHAndP2WPKHAreClaimable() {
        XCTAssertEqual(BtcAddressType.p2pkh.claimSignatureKind, .p2pkh)
        XCTAssertEqual(BtcAddressType.p2wpkh.claimSignatureKind, .p2wpkh)
        XCTAssertFalse(BtcAddressType.p2shP2wpkh.isClaimable)
        XCTAssertFalse(BtcAddressType.p2wsh.isClaimable)
        XCTAssertFalse(BtcAddressType.p2tr.isClaimable)
    }

    func testDetectRejectsTestnet() {
        XCTAssertThrowsError(try BtcAddressType.detect("tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx")) { error in
            guard let err = error as? BtcAddressTypeError, case .testnetNotSupported = err else {
                return XCTFail("expected testnetNotSupported, got \(error)")
            }
        }
    }

    func testDetectRejectsUnknownPrefix() {
        XCTAssertThrowsError(try BtcAddressType.detect("xyz123"))
    }
}
