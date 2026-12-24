//
//  RemoveLegacyMLDSACoinsMigrationTests.swift
//  VultisigAppTests
//

import XCTest
import SwiftData
@testable import VultisigApp

@MainActor
final class RemoveLegacyMLDSACoinsMigrationTests: XCTestCase {
    private var token: TestContextToken?

    override func setUpWithError() throws {
        token = try TestStore.installInMemoryContainer()
    }

    override func tearDownWithError() throws {
        TestStore.restore(token)
        token = nil
    }

    private func makeCoin(_ meta: CoinMeta, publicKey: String) -> Coin {
        Coin(asset: meta, address: "addr", hexPublicKey: publicKey)
    }

    func test_removesCoinOfLegacyKeyAndKeepsOtherChains() throws {
        let vault = TestStore.makeVault()
        vault.publicKeyMLDSA44 = "legacy"
        let bitcoin = try XCTUnwrap(TokensStore.TokenSelectionAssets.first { $0.chain == .bitcoin && $0.isNativeToken })
        vault.coins.append(contentsOf: [
            makeCoin(TokensStore.qbtc, publicKey: "legacy"),
            makeCoin(bitcoin, publicKey: "btc")
        ])
        try Storage.shared.save()

        try RemoveLegacyMLDSACoinsMigration().migrate()

        XCTAssertEqual(vault.coins.map(\.chain), [.bitcoin])
        XCTAssertEqual(vault.publicKeyMLDSA44, "legacy")
    }

    func test_keepsCoinOfCurrentKey() throws {
        let vault = TestStore.makeVault()
        vault.publicKeyMLDSA65 = "current"
        vault.coins.append(makeCoin(TokensStore.qbtc, publicKey: "current"))
        try Storage.shared.save()

        try RemoveLegacyMLDSACoinsMigration().migrate()

        XCTAssertEqual(vault.coins.map(\.chain), [.qbtc])
    }
}
