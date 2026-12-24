//
//  RemoveLegacyMLDSACoinsMigration.swift
//  VultisigApp
//

import SwiftData

/// Removes stored ML-DSA chain coins that were not derived from the vault's
/// ML-DSA-65 key. Their address belongs to an ML-DSA-44 key that can no longer
/// sign, so keeping them would let the user receive or claim funds they cannot
/// spend. The key and its share stay on the vault; the coin is derived again
/// when the chain is enabled with an ML-DSA-65 key.
struct RemoveLegacyMLDSACoinsMigration: @MainActor AppMigration {
    private enum MigrationError: Error {
        case missingModelContext
    }

    let version: Int = 9
    var description: String { "Removing coins derived from ML-DSA-44 keys" }

    @MainActor
    func migrate() throws {
        guard let modelContext = Storage.shared.modelContext else {
            throw MigrationError.missingModelContext
        }

        for vault in try modelContext.fetch(FetchDescriptor<Vault>()) {
            let stale = vault.coins.filter {
                $0.chain.signingKeyType == .MLDSA && $0.hexPublicKey != vault.publicKeyMLDSA65
            }
            try CoinService.removeCoins(coins: stale, vault: vault)
        }

        try Storage.shared.save()
    }
}
