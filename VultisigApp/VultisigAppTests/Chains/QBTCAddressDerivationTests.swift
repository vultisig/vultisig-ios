//
//  QBTCAddressDerivationTests.swift
//  VultisigAppTests
//
//  QBTC derives ML-DSA-65 account addresses as Bech32("qbtc", SHA256(pubkey)[:20]).
//  The vector matches `deriveQbtcAddress` in vultisig-sdk.
//

@testable import VultisigApp
import XCTest

final class QBTCAddressDerivationTests: XCTestCase {
    func testAddressIsBech32OfTruncatedSHA256() throws {
        let publicKey = String(repeating: "0123456789abcdef", count: 4)
        XCTAssertEqual(
            try CoinFactory.generateQBTCAddress(publicKeyMLDSA44: publicKey),
            "qbtc1fzz0m2h7537znl48zkwsmtwansy96csqd9q9zp"
        )
    }

    func testAddressRejectsInvalidPublicKey() {
        XCTAssertThrowsError(try CoinFactory.generateQBTCAddress(publicKeyMLDSA44: ""))
        XCTAssertThrowsError(try CoinFactory.generateQBTCAddress(publicKeyMLDSA44: "not-hex"))
    }
}
