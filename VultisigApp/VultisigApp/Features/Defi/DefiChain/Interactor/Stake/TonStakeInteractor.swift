//
//  TonStakeInteractor.swift
//  VultisigApp
//

import Foundation
import OSLog
import WalletCore

private let logger = Log.defi.interactor

private struct TonStakeSnapshot {
    let meta: CoinMeta
    let address: String
    let decimals: Int
}

/// Builds the user's TON nominator-pool staking positions for the DeFi tab.
/// Positions come from tonapi's nominator endpoint (`/v2/staking/nominator/
/// {address}/pools`) — the authoritative source, since the Vultisig
/// `/ton/v3/wallet` `pools` field does not populate. APY is decorated from
/// tonapi.io and degrades to "no APR" when unavailable. Standard nominator
/// pools support full withdrawal only, so the position carries no
/// partial-unstake metadata.
struct TonStakeInteractor: StakeInteractor {
    private let service = TonService.shared

    func fetchStakePositions(vault: Vault) async -> [StakePositionData] {
        guard let snapshot = await tonSnapshot(in: vault) else { return [] }

        // TON nominator staking is a single, always-relevant position (like
        // Tron's frozen TRX), so it is NOT gated behind the per-coin opt-in
        // (`defiPositions[.ton].staking`). Whenever the wallet has a nominator
        // stake the position is returned, shown, and counted — no manual
        // "select positions" step. THOR/Maya/Cosmos keep their opt-in.
        let pools: [TonAccountStakingInfo]
        do {
            pools = try await service.getNominatorPools(address: snapshot.address)
        } catch {
            logger.error("Error fetching TON nominator pools: \(error.localizedDescription, privacy: .private)")
            return []
        }

        // The persisted stake row is keyed by `coin`, and a TON wallet stakes
        // into a single nominator pool at a time, so aggregate into one
        // position. Pick the pool with the largest total stake (`totalStake`)
        // and keep its address for add-more / unstake.
        guard let primary = pools.max(by: { $0.totalStake < $1.totalStake }) else {
            return [StakePositionData(coin: snapshot.meta, type: .stake, amount: 0, availableToUnstake: 0)]
        }

        let poolInfo = await service.getStakingPoolInfo(poolAddress: primary.pool)

        return [Self.position(for: primary, poolInfo: poolInfo, coin: snapshot.meta, decimals: snapshot.decimals)]
    }

    /// Maps one nominator-pool participation to the DeFi stake position.
    static func position(
        for info: TonAccountStakingInfo,
        poolInfo: TonStakingPoolInfo?,
        coin: CoinMeta,
        decimals: Int
    ) -> StakePositionData {
        let stakedAmount = info.totalStake.description.toDecimal() / pow(Decimal(10), decimals)

        let normalizedAddress = TONAddressConverter.toUserFriendly(
            address: info.pool,
            bounceable: true,
            testnet: false
        ) ?? info.pool

        // tonapi reports `apy` as a percentage (13.27 → 13.27%); the staking
        // card formats with `.percent`, which expects the fraction.
        let apr: Double? = poolInfo?.apy.map { $0 / 100 }

        // A nominator withdrawal is two-step/cyclic: the first unstake REQUESTS
        // the withdrawal (`pending_withdraw`) and the funds stay locked until the
        // validation cycle ends. While it is pending, block both staking more and
        // unstaking again, and surface roughly when the funds unlock. A settled
        // Whales withdrawal (`ready_withdraw`) is not locked: it is claimed with
        // a second `Withdraw`, i.e. unstaking again.
        let withdrawalPending = info.pendingWithdraw > 0
        // The position locks on a non-nil unlock time, so a pending withdrawal
        // with no `cycle_end` still needs one.
        let withdrawalUnlockTime: TimeInterval? = withdrawalPending
            ? poolInfo?.cycleEnd.map(TimeInterval.init) ?? StakePosition.unknownUnlockTime
            : nil

        return StakePositionData(
            coin: coin,
            type: .stake,
            amount: stakedAmount,
            // A nominator withdrawal unwinds the whole stake; whether it is
            // currently permitted is `withdrawalUnlockTime`, not a ceiling.
            availableToUnstake: stakedAmount,
            apr: apr,
            poolAddress: normalizedAddress,
            poolImplementation: poolInfo?.implementation,
            poolName: poolInfo?.name,
            canStake: !withdrawalPending,
            withdrawalUnlockTime: withdrawalUnlockTime
        )
    }
}

private extension TonStakeInteractor {
    @MainActor
    func tonSnapshot(in vault: Vault) -> TonStakeSnapshot? {
        guard let coin = vault.coins.first(where: { $0.chain == .ton && $0.isNativeToken }) else {
            return nil
        }
        return TonStakeSnapshot(meta: coin.toCoinMeta(), address: coin.address, decimals: coin.decimals)
    }
}
