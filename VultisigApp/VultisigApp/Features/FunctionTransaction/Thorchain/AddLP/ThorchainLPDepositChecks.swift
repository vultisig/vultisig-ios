//
//  ThorchainLPDepositChecks.swift
//  VultisigApp
//
//  The THORChain LP add refusals that need more than the inbound route: an
//  external pool whose deposits mimir has paused, a paired add the vault's LP
//  record cannot take, and an amount under the chain's dust threshold.
//  THORChain refunds the first two minus fees and silently keeps the last.
//

import BigInt
import Foundation
import OSLog

private let logger = Log.send.viewModel

/// The network reads `ThorchainLPDepositChecks` depends on. Closures rather
/// than a protocol, like `ThorchainLPDestinationResolver.InboundAddressFetch`,
/// so tests can answer them without the network.
struct ThorchainLPDepositReads {
    /// A mimir value; THORChain answers -1 for a key that is not set.
    let mimir: @Sendable (_ key: String) async throws -> Int
    /// The record `runeAddress` holds on `pool`.
    let liquidityProvider: @Sendable (_ pool: String, _ runeAddress: String) async throws -> THORChainLiquidityProviderResponse

    static let live = ThorchainLPDepositReads(
        mimir: { key in try await ThorchainService.shared.fetchMimirValue(key: key) },
        liquidityProvider: { pool, runeAddress in
            try await ThorchainService.shared.fetchLiquidityProvider(pool: pool, address: runeAddress)
        }
    )
}

enum ThorchainLPDepositChecks {

    /// thornode keeps every pool amount, dust thresholds included, at 1e8.
    private static let poolDecimals = 8

    /// The chain prefix of THORChain's own pools (`THOR.TCY`, `THOR.RUJI`).
    static let thorchainPoolChain = "THOR"

    /// The chain a pool id names, uppercased: `BTC` for `BTC.BTC`.
    static func poolChain(of pool: String) -> String {
        String(pool.prefix { $0 != "." }).uppercased()
    }

    /// Why THORChain would refund or ignore this paired add, localized, or nil
    /// when it would credit it. A read that fails is a refusal; only
    /// cancellation throws.
    ///
    /// - Parameters:
    ///   - inbounds: the inbound addresses the destination was resolved from.
    @MainActor
    static func refusal(
        depositing coin: Coin,
        amount: BigInt,
        pool: String,
        pairedAddress: String,
        inbounds: [InboundAddress],
        reads: ThorchainLPDepositReads
    ) async throws(CancellationError) -> String? {
        let isThorchainPool = poolChain(of: pool) == thorchainPoolChain
        let isRuneSide = coin.chain == .thorChain
        if !isThorchainPool, !isRuneSide,
           let minimum = minimumInbound(for: coin, inbounds: inbounds), amount < minimum {
            let formatted = AmountFormatter.formatCryptoAmount(value: coin.decimal(for: minimum), coin: coin.toCoinMeta())
            return String(format: "addLpAmountBelowMinimum".localized, formatted)
        }

        let runeAddress = isRuneSide ? coin.address : pairedAddress
        let assetAddress = isRuneSide ? pairedAddress : coin.address
        do {
            // An add to THORChain's own pools is a native `MsgDeposit`: if
            // THORChain refuses it, the tx fails and nothing moves but the fee.
            async let isPoolPaused = isThorchainPool ? false : reads.mimir(depositPauseMimirKey(for: pool)) > 0
            async let record = reads.liquidityProvider(pool, runeAddress)
            if try await isPoolPaused {
                return String(format: "addLpPoolDepositsPaused".localized, pool)
            }
            return pairingRefusal(record: try await record, runeAddress: runeAddress, assetAddress: assetAddress, pool: pool)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            logger.error("THORChain LP deposit checks failed for \(pool, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return "addLpChecksUnavailable".localized
        }
    }

    /// `PAUSELPDEPOSIT-BTC-BTC` for `BTC.BTC`: the pool id uppercased, its
    /// chain separator a dash.
    static func depositPauseMimirKey(for pool: String) -> String {
        var key = pool.uppercased()
        if let separator = key.firstIndex(of: ".") {
            key.replaceSubrange(separator...separator, with: "-")
        }
        return "PAUSELPDEPOSIT-\(key)"
    }

    /// thornode's address rules for an add naming both addresses
    /// (`errAddLiquidityMismatchAddr`): a record with no units takes the
    /// addresses the add names unless a pending half already fixed others; a
    /// live record keeps the asset address it was created with, or none.
    static func pairingRefusal(
        record: THORChainLiquidityProviderResponse,
        runeAddress: String,
        assetAddress: String,
        pool: String
    ) -> String? {
        guard isPositive(record.units) else {
            let hasPendingHalf = isPositive(record.pendingRune) || isPositive(record.pendingAsset)
            let isSamePair = isSameAddress(record.runeAddress, runeAddress)
                && isSameAddress(record.assetAddress, assetAddress)
            return !hasPendingHalf || isSamePair
                ? nil
                : String(format: "addLpPendingAddressMismatch".localized, pool)
        }
        guard let recordAssetAddress = record.assetAddress, recordAssetAddress.isNotEmpty else {
            return String(format: "addLpPositionHasNoAssetAddress".localized, pool)
        }
        return isSameAddress(recordAssetAddress, assetAddress)
            ? nil
            : String(format: "addLpPositionPairedElsewhere".localized, pool)
    }

    /// The smallest amount of `coin`, in its own units, the inbound's
    /// observers credit, or nil when the inbound publishes no threshold.
    private static func minimumInbound(for coin: Coin, inbounds: [InboundAddress]) -> BigInt? {
        let chainName = ThorchainService.getInboundChainName(for: coin.chain).uppercased()
        guard let raw = inbounds.first(where: { $0.chain.uppercased() == chainName })?.dust_threshold,
              let threshold = BigInt(raw) else {
            return nil
        }
        return rescaledDustThreshold(threshold, toDecimals: coin.decimals)
    }

    /// Rounded up when the coin has fewer decimals than 8: thornode scales such
    /// an amount up exactly, so anything below the fractional threshold is dust.
    static func rescaledDustThreshold(_ threshold: BigInt, toDecimals decimals: Int) -> BigInt {
        guard decimals < poolDecimals else {
            return threshold * BigInt(10).power(decimals - poolDecimals)
        }
        let divisor = BigInt(10).power(poolDecimals - decimals)
        return (threshold + divisor - 1) / divisor
    }

    private static func isPositive(_ value: String) -> Bool {
        BigInt(value).map { $0 > 0 } ?? false
    }

    private static func isSameAddress(_ lhs: String?, _ rhs: String) -> Bool {
        (lhs ?? .empty).lowercased() == rhs.lowercased()
    }
}

extension ThorchainService {
    /// A network mimir's value; THORChain answers -1 for a key that is not set.
    func fetchMimirValue(key: String) async throws -> Int {
        let response = try await httpClient.request(mainnet(.mimir(key: key)))
        guard let body = String(data: response.data, encoding: .utf8),
              let value = Int(body.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw HelperError.runtimeError("Unreadable mimir \(key)")
        }
        return value
    }

    /// The record `address` holds on `pool`; thornode answers an address with
    /// no record with zero units rather than an error.
    func fetchLiquidityProvider(pool: String, address: String) async throws -> THORChainLiquidityProviderResponse {
        try await httpClient.request(
            mainnet(.poolLiquidityProvider(asset: pool, address: address)),
            responseType: THORChainLiquidityProviderResponse.self
        ).data
    }
}
