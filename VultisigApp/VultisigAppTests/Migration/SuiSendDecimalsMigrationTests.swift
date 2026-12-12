//
//  SuiSendDecimalsMigrationTests.swift
//  VultisigAppTests
//

import XCTest
import SwiftData
@testable import VultisigApp

@MainActor
final class SuiSendDecimalsMigrationTests: XCTestCase {
    private var token: TestContextToken?

    override func setUpWithError() throws {
        token = try TestStore.installInMemoryContainer()
    }

    override func tearDownWithError() throws {
        TestStore.restore(token)
        token = nil
    }

    private func makeCoin(chain: Chain, ticker: String, decimals: Int, contract: String) -> Coin {
        let meta = CoinMeta(
            chain: chain,
            ticker: ticker,
            logo: "",
            decimals: decimals,
            priceProviderId: "",
            contractAddress: contract,
            isNativeToken: false
        )
        return Coin(asset: meta, address: "addr", hexPublicKey: "pub")
    }

    func test_catalogSendHasSixDecimals() throws {
        let send = TokensStore.TokenSelectionAssets.first {
            $0.chain == .sui && SuiCoinType.matches($0.contractAddress, SuiSendDecimalsMigration.sendCoinType)
        }
        XCTAssertEqual(send?.decimals, 6)
    }

    func test_migratesStoredSendFromNineToSix() throws {
        let vault = TestStore.makeVault()
        let send = makeCoin(chain: .sui, ticker: "SEND", decimals: 9, contract: SuiSendDecimalsMigration.sendCoinType)
        send.rawBalance = "500000000"
        vault.coins.append(send)
        try Storage.shared.save()

        try SuiSendDecimalsMigration().migrate()

        XCTAssertEqual(send.decimals, 6)
        XCTAssertEqual(send.rawBalance, "500000000")
    }

    func test_isIdempotent() throws {
        let vault = TestStore.makeVault()
        let send = makeCoin(chain: .sui, ticker: "SEND", decimals: 9, contract: SuiSendDecimalsMigration.sendCoinType)
        vault.coins.append(send)
        try Storage.shared.save()

        try SuiSendDecimalsMigration().migrate()
        try SuiSendDecimalsMigration().migrate()

        XCTAssertEqual(send.decimals, 6)
    }

    func test_leavesOtherTokensAndChainsUntouched() throws {
        let vault = TestStore.makeVault()
        // Different Sui coin with the same ticker is matched by type, so it is left alone.
        let fakeSend = makeCoin(chain: .sui, ticker: "SEND", decimals: 9, contract: "0xabc::send::SEND")
        let deep = makeCoin(chain: .sui, ticker: "DEEP", decimals: 6, contract: "0xdeep::deep::DEEP")
        let eth = makeCoin(chain: .ethereum, ticker: "SEND", decimals: 9, contract: SuiSendDecimalsMigration.sendCoinType)
        vault.coins.append(contentsOf: [fakeSend, deep, eth])
        try Storage.shared.save()

        try SuiSendDecimalsMigration().migrate()

        XCTAssertEqual(fakeSend.decimals, 9)
        XCTAssertEqual(deep.decimals, 6)
        XCTAssertEqual(eth.decimals, 9)
    }
}
