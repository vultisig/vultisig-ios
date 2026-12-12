//
//  SwapKitTokensPickerFlagTests.swift
//  VultisigAppTests
//
//  Pins the destination-coin-picker invariant for the SwapKit token-list
//  expansion: the merge step prepends SwapKit's novel tokens to the
//  curated/1inch/Jupiter union and tags only the residual SwapKit-only
//  entries.
//

import XCTest
@testable import VultisigApp

final class SwapKitTokensPickerFlagTests: XCTestCase {

    func testMergeExternalAppendsNovelTokens() throws {
        // Base list (e.g. from 1inch + curated) has ETH-ETH + USDC. An external
        // provider's bucket adds a token the base list doesn't know about
        // (`NOVL`) — it must append to the merged list.
        let base: [CoinMeta] = [
            CoinMeta(chain: .ethereum, ticker: "ETH", logo: "", decimals: 18, priceProviderId: "ethereum", contractAddress: "", isNativeToken: true),
            CoinMeta(chain: .ethereum, ticker: "USDC", logo: "", decimals: 6, priceProviderId: "usd-coin", contractAddress: "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", isNativeToken: false)
        ]
        let novel = CoinMeta(chain: .ethereum, ticker: "NOVL", logo: "", decimals: 18, priceProviderId: "", contractAddress: "0x0000000000000000000000000000000000000abc", isNativeToken: false)
        let bucket = DestinationTokenBucket(
            chain: .ethereum,
            tokens: [novel],
            uniqueIds: [novel.uniqueId]
        )
        let merged = SwapCoinSelectionLogic.mergeExternal(base: base, externals: [bucket])
        XCTAssertEqual(merged.count, 3, "Novel external token must append")
        XCTAssertEqual(merged.last?.ticker, "NOVL")
    }

    func testMergeExternalDropsTokensAlreadyInBase() throws {
        // Overlap case — 1inch already discovered USDC. SwapKit's USDC must
        // NOT duplicate in the picker.
        let usdc = CoinMeta(chain: .ethereum, ticker: "USDC", logo: "", decimals: 6, priceProviderId: "usd-coin", contractAddress: "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48", isNativeToken: false)
        let base = [usdc]
        let bucket = DestinationTokenBucket(
            chain: .ethereum,
            tokens: [usdc],
            uniqueIds: [usdc.uniqueId]
        )
        let merged = SwapCoinSelectionLogic.mergeExternal(base: base, externals: [bucket])
        XCTAssertEqual(merged.count, 1, "Overlap must not duplicate")
    }

    func testCollapseToSingleNativeKeepsCuratedAndDropsStaleTickerNative() throws {
        // After the Toncoin → GRAM rebrand the curated native is GRAM, but
        // SwapKit's token list (and any legacy persisted coin) still surfaces
        // the native as "TON". Both are native + empty-contract, so the
        // uniqueId dedup keeps them separate. The picker must show one native.
        let gram = CoinMeta(chain: .ton, ticker: "GRAM", logo: "ton", decimals: 9, priceProviderId: "the-open-network", contractAddress: "", isNativeToken: true)
        let usdt = CoinMeta(chain: .ton, ticker: "USDT", logo: "usdt", decimals: 6, priceProviderId: "tether", contractAddress: "EQjetton", isNativeToken: false)
        let staleTon = CoinMeta(chain: .ton, ticker: "TON", logo: "https://example/ton.png", decimals: 9, priceProviderId: "the-open-network", contractAddress: "", isNativeToken: true)

        let collapsed = SwapCoinSelectionLogic.collapseToSingleNative([gram, usdt, staleTon])

        XCTAssertEqual(collapsed.map { $0.ticker }, ["GRAM", "USDT"], "Curated native kept, stale-ticker native dropped, non-native untouched")
        XCTAssertEqual(collapsed.filter { $0.isNativeToken }.count, 1, "Exactly one native asset per chain")
    }

    func testCollapseToSingleNativePreservesListWithoutDuplicateNatives() throws {
        let eth = CoinMeta(chain: .ethereum, ticker: "ETH", logo: "eth", decimals: 18, priceProviderId: "ethereum", contractAddress: "", isNativeToken: true)
        let usdc = CoinMeta(chain: .ethereum, ticker: "USDC", logo: "usdc", decimals: 6, priceProviderId: "usd-coin", contractAddress: "0xa0b8", isNativeToken: false)

        let collapsed = SwapCoinSelectionLogic.collapseToSingleNative([eth, usdc])

        XCTAssertEqual(collapsed.map { $0.ticker }, ["ETH", "USDC"], "No duplicate native → list unchanged")
    }

    private func makeCoin(
        chain: Chain,
        ticker: String,
        contractAddress: String = "",
        isNativeToken: Bool
    ) -> Coin {
        let meta = CoinMeta(
            chain: chain,
            ticker: ticker,
            logo: ticker.lowercased(),
            decimals: 9,
            priceProviderId: "",
            contractAddress: contractAddress,
            isNativeToken: isNativeToken
        )
        return Coin(asset: meta, address: "addr", hexPublicKey: "pub")
    }

    func testCatalogUsesExactIdentifierForLegacyNativeTicker() async {
        let catalog = SwapKitAssetCatalog()
        let token = SwapKitToken(
            chain: "TON",
            chainId: "ton",
            address: "",
            ticker: "GRAM",
            identifier: "TON.GRAM",
            name: "Gram",
            decimals: 9,
            logoURI: nil,
            coingeckoId: "the-open-network"
        )
        await catalog.setSnapshot(Self.snapshot(tokens: [token]))
        let legacy = makeCoin(chain: .ton, ticker: "TON", isNativeToken: true)

        let identifier = await catalog.identifier(for: SwapKitAssetKey(coin: legacy))

        XCTAssertEqual(identifier, "TON.GRAM")
    }

    func testCatalogReturnsNilForUnlistedAsset() async {
        let catalog = SwapKitAssetCatalog()
        await catalog.setSnapshot(Self.snapshot(tokens: []))
        let eth = makeCoin(chain: .ethereum, ticker: "ETH", isNativeToken: true)

        let identifier = await catalog.identifier(for: SwapKitAssetKey(coin: eth))

        XCTAssertNil(identifier)
    }

    func testCatalogCollapsesEvmIdentifierAddressCasing() async {
        let catalog = SwapKitAssetCatalog()
        let lowercased = SwapKitToken(
            chain: "ETH",
            chainId: "1",
            address: "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48",
            ticker: "USDC",
            identifier: "ETH.USDC-0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48",
            name: "USD Coin",
            decimals: 6,
            logoURI: nil,
            coingeckoId: "usd-coin"
        )
        let checksummed = SwapKitToken(
            chain: "ETH",
            chainId: "1",
            address: "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48",
            ticker: "USDC",
            identifier: "ETH.USDC-0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48",
            name: "USD Coin",
            decimals: 6,
            logoURI: nil,
            coingeckoId: "usd-coin"
        )
        await catalog.setSnapshot(
            SwapKitAssetCatalog.buildSnapshot(
                responses: [
                    SwapKitTokensResponse(provider: "LOWER", count: 1, tokens: [lowercased]),
                    SwapKitTokensResponse(provider: "CHECKSUM", count: 1, tokens: [checksummed])
                ],
                unreadProviderChainIds: []
            )
        )
        let coin = makeCoin(
            chain: .ethereum,
            ticker: "USDC",
            contractAddress: lowercased.address ?? "",
            isNativeToken: false
        )

        let identifier = await catalog.identifier(for: SwapKitAssetKey(coin: coin))

        XCTAssertEqual(identifier, lowercased.identifier)
    }

    @MainActor
    func testCacheSeededSnapshotReturnsBuckets() async {
        let novel = CoinMeta(chain: .arbitrum, ticker: "NOVL", logo: "", decimals: 18, priceProviderId: "", contractAddress: "0x000000000000000000000000000000000000000A", isNativeToken: false)
        let bucket = DestinationTokenBucket(
            chain: .arbitrum,
            tokens: [novel],
            uniqueIds: [novel.uniqueId]
        )
        let cache = SwapKitTokensCache()
        await cache.setSnapshot(buckets: [.arbitrum: bucket])
        let read = await cache.tokens(for: .arbitrum)
        XCTAssertEqual(read.tokens.count, 1)
        XCTAssertEqual(read.tokens.first?.ticker, "NOVL")
    }

    private static func snapshot(tokens: [SwapKitToken]) -> SwapKitAssetCatalogSnapshot {
        SwapKitAssetCatalog.buildSnapshot(
            responses: [
                SwapKitTokensResponse(provider: "TEST", count: tokens.count, tokens: tokens)
            ],
            unreadProviderChainIds: []
        )
    }
}
