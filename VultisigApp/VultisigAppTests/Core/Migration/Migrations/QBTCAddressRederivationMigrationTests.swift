//
//  QBTCAddressRederivationMigrationTests.swift
//  VultisigAppTests
//

import XCTest
import SwiftData
@testable import VultisigApp

@MainActor
final class QBTCAddressRederivationMigrationTests: XCTestCase {
    private var token: TestContextToken?

    /// The SDK's `deriveQbtcAddress` vector (see `QBTCAddressDerivationTests`).
    private static let publicKey = String(repeating: "0123456789abcdef", count: 4)
    private static let derivedAddress = "qbtc1fzz0m2h7537znl48zkwsmtwansy96csqd9q9zp"
    /// Stands in for the address the RIPEMD160(SHA256(pubkey)) scheme stored.
    private static let legacyAddress = "qbtc1legacy0000000000000000000000000000000"

    override func setUpWithError() throws {
        token = try TestStore.installInMemoryContainer()
    }

    override func tearDownWithError() throws {
        TestStore.restore(token)
        token = nil
    }

    private func makeCoin(chain: Chain, ticker: String, address: String, hexPublicKey: String) -> Coin {
        let meta = CoinMeta(
            chain: chain,
            ticker: ticker,
            logo: ticker.lowercased(),
            decimals: 8,
            priceProviderId: "",
            contractAddress: "",
            isNativeToken: true
        )
        let coin = Coin(asset: meta, address: address, hexPublicKey: hexPublicKey)
        coin.rawBalance = "100"
        return coin
    }

    func test_rederivesLegacyQBTCAddressAndId() throws {
        let vault = TestStore.makeVault()
        vault.publicKeyMLDSA65 = Self.publicKey
        let qbtc = makeCoin(chain: .qbtc, ticker: "QBTC", address: Self.legacyAddress, hexPublicKey: Self.publicKey)
        vault.coins.append(qbtc)
        try Storage.shared.save()

        try QBTCAddressRederivationMigration().migrate()

        XCTAssertEqual(qbtc.address, Self.derivedAddress)
        XCTAssertEqual(qbtc.id, qbtc.toCoinMeta().coinId(address: Self.derivedAddress))
        XCTAssertEqual(qbtc.rawBalance, .zero, "the cached balance belonged to the old address")
    }

    func test_isIdempotentAndKeepsCurrentCoins() throws {
        let vault = TestStore.makeVault()
        vault.publicKeyMLDSA65 = Self.publicKey
        let qbtc = makeCoin(chain: .qbtc, ticker: "QBTC", address: Self.derivedAddress, hexPublicKey: Self.publicKey)
        vault.coins.append(qbtc)
        try Storage.shared.save()

        try QBTCAddressRederivationMigration().migrate()
        try QBTCAddressRederivationMigration().migrate()

        XCTAssertEqual(qbtc.address, Self.derivedAddress)
        XCTAssertEqual(qbtc.rawBalance, "100", "a coin already at its derived address keeps its balance")
    }

    func test_leavesOtherChainsAndUnderivableCoinsUntouched() throws {
        let vault = TestStore.makeVault()
        vault.publicKeyMLDSA65 = Self.publicKey
        let btc = makeCoin(chain: .bitcoin, ticker: "BTC", address: "bc1qexample", hexPublicKey: Self.publicKey)
        let broken = makeCoin(chain: .qbtc, ticker: "QBTC", address: Self.legacyAddress, hexPublicKey: "")
        vault.coins.append(btc)
        vault.coins.append(broken)
        try Storage.shared.save()

        try QBTCAddressRederivationMigration().migrate()

        XCTAssertEqual(btc.address, "bc1qexample")
        XCTAssertEqual(broken.address, Self.legacyAddress)
    }
}
