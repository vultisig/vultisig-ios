//
//  SuiSendDecimalsMigration.swift
//  VultisigApp
//

import SwiftData

/// Fixes stored Sui SEND coins that were added with 9 decimals. The on-chain
/// `coinMetadata` reports 6, and `Coin.decimals` is copied once from the
/// catalog and never refreshed, so existing vaults showed (and sent) amounts
/// off by 1000x. `rawBalance` is already in base units, so only `decimals`
/// changes. Matched by coin type, not ticker.
struct SuiSendDecimalsMigration: @MainActor AppMigration {
    static let sendCoinType = "0xb45fcfcc2cc07ce0702cc2d229621e046c906ef14d9b25e8e4d25f6e8763fef7::send::SEND"

    let version: Int = 8

    let description: String = "Correcting Sui SEND token decimals from 9 to 6"

    @MainActor
    func migrate() throws {
        let modelContext = Storage.shared.modelContext

        var fetchVaultDescriptor = FetchDescriptor<Vault>()
        fetchVaultDescriptor.relationshipKeyPathsForPrefetching = [\.coins]

        guard let vaults = try modelContext?.fetch(fetchVaultDescriptor) else {
            return
        }

        for vault in vaults {
            for coin in vault.coins where coin.chain == .sui
                && coin.decimals == 9
                && SuiCoinType.matches(coin.contractAddress, Self.sendCoinType) {
                coin.decimals = 6
            }
        }

        try Storage.shared.save()
    }
}
