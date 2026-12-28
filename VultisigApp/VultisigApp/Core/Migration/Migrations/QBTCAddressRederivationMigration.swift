//
//  QBTCAddressRederivationMigration.swift
//  VultisigApp
//

import OSLog
import SwiftData

private let logger = Logger(subsystem: "com.vultisig.app", category: "qbtc-address-rederivation-migration")

/// Re-derives the address of every persisted QBTC coin with the ML-DSA-65
/// scheme, `bech32("qbtc", SHA256(pubkey)[:20])`. `Coin.address` and the
/// address-bearing `Coin.id` are stored values that are never refreshed, so a
/// coin added before the change would keep its RIPEMD160(SHA256(pubkey))
/// address and send, stake and claim from an account the key no longer
/// controls. The cached balance belongs to the old address and is cleared;
/// the next refresh fetches the new one. Idempotent: a coin already at its
/// derived address is left alone.
struct QBTCAddressRederivationMigration: @MainActor AppMigration {
    private enum MigrationError: Error {
        case missingModelContext
    }

    let version: Int = 10

    let description: String = "Re-deriving QBTC addresses for ML-DSA-65"

    @MainActor
    func migrate() throws {
        guard let modelContext = Storage.shared.modelContext else {
            throw MigrationError.missingModelContext
        }

        var vaultDescriptor = FetchDescriptor<Vault>()
        vaultDescriptor.relationshipKeyPathsForPrefetching = [\.coins]

        for vault in try modelContext.fetch(vaultDescriptor) {
            for coin in vault.coins where coin.chain == .qbtc && coin.hexPublicKey == vault.publicKeyMLDSA65 {
                let address: String
                do {
                    address = try CoinFactory.generateQBTCAddress(publicKeyMLDSA65: coin.hexPublicKey)
                } catch {
                    // Leave the coin as it is: without a usable key there is
                    // no address to move it to. Logged so the skip is visible.
                    // The error text embeds the public key, so only its length
                    // is logged.
                    logger.error("[Migration] Skipping QBTC coin \(coin.ticker, privacy: .public): no address derivable from its \(coin.hexPublicKey.count)-char public key")
                    continue
                }
                guard address != coin.address else { continue }
                coin.address = address
                coin.id = coin.toCoinMeta().coinId(address: address)
                coin.rawBalance = .zero
                coin.stakedBalance = .zero
            }
        }

        try Storage.shared.save()
    }
}
