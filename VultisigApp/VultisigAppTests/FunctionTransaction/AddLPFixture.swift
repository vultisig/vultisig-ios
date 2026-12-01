//
//  AddLPFixture.swift
//  VultisigAppTests
//
//  Coins, pools and inbound-address answers for the Add-LP migration tests.
//
//  The inbound fixture deliberately gives ETH a vault address and a router that
//  are different strings. Every wrong-destination assertion in these suites is
//  "the recipient is the router, not the vault" or the reverse, and neither can
//  fail against a fixture where the two happen to be equal.
//

import BigInt
import Foundation
@testable import VultisigApp

enum AddLPFixture {

    // MARK: - Addresses

    static let ethVault = "0xethinboundvault"
    static let ethRouter = "0xethrouter0000000000000000000000000000000"
    static let btcVault = "bc1qethinboundvaultbtc0000000000000"
    /// The address the RUNE fixture carries — the same one a paired-address
    /// memo is expected to name.
    static let thorAddress = FunctionActionFixture.thorAddress

    // MARK: - Coins

    static func ether(rawBalance: String = "5000000000000000000") -> Coin {
        FunctionActionFixture.makeCoin(
            .ethereum,
            ticker: "ETH",
            decimals: 18,
            isNative: true,
            rawBalance: rawBalance,
            address: "0xsender"
        )
    }

    static func usdc(rawBalance: String = "5000000000") -> Coin {
        let coin = FunctionActionFixture.makeCoin(
            .ethereum,
            ticker: "USDC",
            decimals: 6,
            isNative: false,
            rawBalance: rawBalance,
            address: "0xsender"
        )
        coin.contractAddress = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
        return coin
    }

    static func bitcoin(rawBalance: String = "100000000") -> Coin {
        FunctionActionFixture.makeBTC(rawBalance: rawBalance)
    }

    static func rune(rawBalance: String = "100000000000") -> Coin {
        FunctionActionFixture.makeRUNE(rawBalance: rawBalance)
    }

    // MARK: - Pools

    static let ethPool = "ETH.ETH"
    static let usdcPool = "ETH.USDC-0XA0B86991C6218B36C1D19D4A2E9EB0CE3606EB48"
    static let btcPool = "BTC.BTC"

    static func pool(_ asset: String) -> ThorchainPool {
        ThorchainPool(
            asset: asset,
            status: "Available",
            balanceAsset: "1000",
            balanceRune: "1000",
            poolUnits: "1000",
            lpUnits: "1000",
            synthUnits: "0",
            synthSupply: "0",
            pendingInboundAsset: "0",
            pendingInboundRune: "0"
        )
    }

    // MARK: - Inbound addresses

    static func inbound(
        chain: String,
        address: String,
        router: String?,
        halted: Bool = false,
        lpActionsPaused: Bool = false
    ) -> InboundAddress {
        InboundAddress(
            chain: chain,
            address: address,
            router: router,
            halted: halted,
            global_trading_paused: false,
            chain_trading_paused: false,
            chain_lp_actions_paused: lpActionsPaused,
            gas_rate: "10",
            gas_rate_units: "gwei",
            dust_threshold: nil,
            outbound_fee: nil,
            outbound_tx_size: nil
        )
    }

    /// Healthy ETH and BTC routes.
    static func healthyInbounds() -> [InboundAddress] {
        [
            inbound(chain: "ETH", address: ethVault, router: ethRouter),
            inbound(chain: "BTC", address: btcVault, router: nil)
        ]
    }

    static let healthyFetch: ThorchainLPDestinationResolver.InboundAddressFetch = { _ in healthyInbounds() }

    // MARK: - Deposit checks

    /// thornode's answer for an address with no record on the pool.
    static let noLiquidityProviderRecord = """
    {"asset": "BTC.BTC", "asset_address": "thor1none", "units": "0", "pending_rune": "0", "pending_asset": "0",
     "rune_deposit_value": "0", "asset_deposit_value": "0", "rune_redeem_value": "0", "asset_redeem_value": "0",
     "luvi_deposit_value": "0", "luvi_redeem_value": "0", "luvi_growth_pct": "0"}
    """

    static let blockHeight = 1_000

    /// No mimir pause on the pool and no LP record for the vault.
    static let openPoolReads = ThorchainLPDepositReads(
        mimir: { _ in -1 },
        liquidityProvider: { _, _ in
            try JSONDecoder().decode(
                THORChainLiquidityProviderResponse.self,
                from: Data(noLiquidityProviderRecord.utf8)
            )
        },
        blockHeight: { AddLPFixture.blockHeight }
    )

    /// `openPoolReads` with these mimir keys set.
    static func reads(mimir values: [String: Int]) -> ThorchainLPDepositReads {
        ThorchainLPDepositReads(
            mimir: { key in values[key] ?? -1 },
            liquidityProvider: openPoolReads.liquidityProvider,
            blockHeight: openPoolReads.blockHeight
        )
    }

    /// A record as thornode returns it; a nil address is omitted, as thornode does.
    static func liquidityProvider(
        rune: String?,
        asset: String?,
        units: String,
        pendingRune: String = "0",
        pendingAsset: String = "0"
    ) throws -> THORChainLiquidityProviderResponse {
        var fields: [String: Any] = [
            "asset": btcPool, "units": units, "pending_rune": pendingRune, "pending_asset": pendingAsset,
            "rune_deposit_value": "0", "asset_deposit_value": "0", "rune_redeem_value": "0",
            "asset_redeem_value": "0", "luvi_deposit_value": "0", "luvi_redeem_value": "0", "luvi_growth_pct": "0"
        ]
        fields["rune_address"] = rune
        fields["asset_address"] = asset
        return try JSONDecoder().decode(
            THORChainLiquidityProviderResponse.self,
            from: JSONSerialization.data(withJSONObject: fields)
        )
    }

    static func inbound(chain: String, address: String, dustThreshold: String) -> InboundAddress {
        InboundAddress(
            chain: chain,
            address: address,
            router: nil,
            halted: false,
            global_trading_paused: false,
            chain_trading_paused: false,
            chain_lp_actions_paused: false,
            gas_rate: "10",
            gas_rate_units: "satsperbyte",
            dust_threshold: dustThreshold,
            outbound_fee: nil,
            outbound_tx_size: nil
        )
    }
}
