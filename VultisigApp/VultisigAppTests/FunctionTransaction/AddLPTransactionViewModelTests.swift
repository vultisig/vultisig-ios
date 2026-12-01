//
//  AddLPTransactionViewModelTests.swift
//  VultisigAppTests
//
//  The defect this migration exists to fix: a destination resolved for the
//  asset the pool picker just replaced.
//
//  The form this replaces resolved the inbound address exactly once, on load,
//  and its pool dropdown then reassigned the source asset without re-resolving
//  anything. Two reachable shapes on one EVM chain, both covered below:
//
//  • **native → ERC-20** — the recipient stayed the inbound VAULT while the
//    deposit was built against the ROUTER, so the approval named the vault as
//    its spender and the deposit failed for lack of allowance.
//  • **ERC-20 → native** — the recipient stayed the ROUTER, no shim was
//    synthesized because the new asset needs no approval, and a plain native
//    transfer was signed straight at the router contract.
//

import BigInt
import XCTest
@testable import VultisigApp

@MainActor
final class AddLPTransactionViewModelTests: XCTestCase {

    private var storeToken: TestContextToken?

    override func setUpWithError() throws {
        try super.setUpWithError()
        storeToken = try TestStore.installInMemoryContainer()
    }

    override func tearDownWithError() throws {
        TestStore.restore(storeToken)
        storeToken = nil
        try super.tearDownWithError()
    }

    // MARK: - Fixtures

    private func makeChainViewModel(
        coin: Coin,
        holdings: [Coin],
        pools: [ThorchainPool] = [
            AddLPFixture.pool(AddLPFixture.ethPool),
            AddLPFixture.pool(AddLPFixture.usdcPool)
        ],
        fetch: @escaping ThorchainLPDestinationResolver.InboundAddressFetch = AddLPFixture.healthyFetch,
        approvalResolver: ERC20ApprovalResolving = StubERC20ApprovalResolver(.approve),
        depositReads: ThorchainLPDepositReads = AddLPFixture.openPoolReads,
        locale: Locale = Locale(identifier: "en_US")
    ) -> AddLPTransactionViewModel {
        let vault = FunctionActionFixture.makeVault(coins: holdings)
        return AddLPTransactionViewModel(
            coin: coin,
            pairedCoin: vault.nativeCoin(for: .thorChain),
            protocolChain: .thorChain,
            poolSource: .chosen,
            vault: vault,
            prefillsFullBalance: false,
            resolveInboundAddresses: fetch,
            fetchPools: { pools },
            approvalResolver: approvalResolver,
            depositReads: depositReads,
            locale: locale
        )
    }

    /// Drives `loadPools()` to completion. The load is a detached task, so a
    /// test that read `pools` straight after `onLoad()` would read an empty list
    /// and pass for the wrong reason.
    private func pool(_ asset: String, status: String) -> ThorchainPool {
        ThorchainPool(
            asset: asset,
            status: status,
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

    private func awaitPools(_ viewModel: AddLPTransactionViewModel) async throws {
        for _ in 0..<200 where viewModel.poolsState == .loading || viewModel.poolsState == .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotEqual(viewModel.poolsState, .idle, "pool load never started")
        XCTAssertNotEqual(viewModel.poolsState, .loading, "pool load never finished")
    }

    private func pool(_ asset: String, in viewModel: AddLPTransactionViewModel) throws -> THORChainAsset {
        try XCTUnwrap(
            viewModel.pools.first { $0.thorchainAsset == asset },
            "\(asset) is not on offer; pools = \(viewModel.pools.map(\.thorchainAsset))"
        )
    }

    // MARK: - native → ERC-20

    /// ⚠️ Open on ETH, pick the `ETH.USDC` pool. The deposit is now an ERC-20
    /// one, so both the recipient and the spender the approval will name must be
    /// the ROUTER — not the inbound vault the native form resolved.
    func testSwitchingFromNativeToAnERC20PoolResolvesTheRouter() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, usdc, AddLPFixture.rune()]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)

        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))
        viewModel.amountField.value = "10"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertEqual(viewModel.coin.ticker, "USDC", "the pool decides which asset is deposited")
        XCTAssertEqual(
            builder.toAddress,
            AddLPFixture.ethRouter,
            "an ERC-20 deposit is built against the router, so the router is also the spender approved"
        )
        XCTAssertNotEqual(
            builder.toAddress,
            AddLPFixture.ethVault,
            "the inbound vault is the address the stale native resolution left behind"
        )
        XCTAssertEqual(builder.approvalDecision?.query.spender, AddLPFixture.ethRouter, "the router is the spender read")
        XCTAssertEqual(builder.memo, "+:\(AddLPFixture.usdcPool):\(AddLPFixture.thorAddress)")
    }

    // MARK: - Continue reads the approval once

    /// An ERC-20 deposit carries the approval read on Continue, for the router
    /// it deposits through and the exact amount it signs.
    func testAnERC20DepositCarriesTheApprovalReadOnContinue() async throws {
        let usdc = AddLPFixture.usdc()
        let resolver = StubERC20ApprovalResolver(.notRequired)
        let viewModel = makeChainViewModel(
            coin: usdc,
            holdings: [AddLPFixture.ether(), usdc, AddLPFixture.rune()],
            approvalResolver: resolver
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))
        viewModel.amountField.value = "10"

        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        let expected = ERC20ApprovalQuery(
            chain: .ethereum,
            token: usdc.contractAddress,
            owner: "0xsender",
            spender: AddLPFixture.ethRouter,
            amount: BigInt(10_000_000)
        )
        XCTAssertEqual(resolver.queries, [expected])
        XCTAssertEqual(builder.approvalDecision, ERC20ApprovalDecision(query: expected, requirement: .notRequired))
    }

    func testANativeDepositReadsNoApproval() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.usdc(), AddLPFixture.rune()],
            approvalResolver: UnexpectedERC20ApprovalResolver()
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.select(pool: try pool(AddLPFixture.ethPool, in: viewModel))
        viewModel.amountField.value = "0.5"

        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertNil(builder.approvalDecision)
    }

    /// A failed read keeps the form, says why, and builds nothing for Verify.
    func testAFailedApprovalReadDoesNotEnterVerify() async throws {
        let usdc = AddLPFixture.usdc()
        let failure = RpcServiceError.rpcError(code: -32005, message: "rate limit exceeded")
        let viewModel = makeChainViewModel(
            coin: usdc,
            holdings: [AddLPFixture.ether(), usdc, AddLPFixture.rune()],
            approvalResolver: StubERC20ApprovalResolver(error: failure)
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))
        viewModel.amountField.value = "10"

        let built = await viewModel.prepareTransactionBuilder()

        XCTAssertNil(built)
        XCTAssertEqual(viewModel.blockingMessage, failure.localizedDescription)
    }

    /// Pricing on the way to Verify copies the transaction; the decision has
    /// to survive it or signing refuses the deposit.
    func testTheDecisionSurvivesPricingOnTheWayToVerify() throws {
        let undecided = lpAdd(decided: nil)
        let decision = ERC20ApprovalDecision(
            query: try XCTUnwrap(ThorchainRouterDepositBuilder.approvalQuery(for: undecided)),
            requirement: .approve
        )

        XCTAssertEqual(lpAdd(decided: decision).copy(gas: 21_000, fee: 42).approvalDecision, decision)
    }

    private func lpAdd(decided decision: ERC20ApprovalDecision?) -> SendTransaction {
        var builder = AddLPTransactionBuilder(
            coin: AddLPFixture.usdc(),
            amount: "10",
            poolName: AddLPFixture.usdcPool,
            pairedAddress: AddLPFixture.thorAddress,
            sendMaxAmount: false,
            toAddress: AddLPFixture.ethRouter
        )
        builder.approvalDecision = decision
        return builder.buildSendTransaction(vault: .example)
    }

    // MARK: - ERC-20 → native

    /// ⚠️ Open on USDC, pick the `ETH.ETH` pool. The deposit is now a plain
    /// native transfer, and its recipient must be the inbound VAULT. Left at the
    /// router the legacy form had resolved, the wallet signed a native transfer
    /// straight to a contract that was never going to credit it.
    func testSwitchingFromAnERC20ToANativePoolResolvesTheInboundVault() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(
            coin: usdc,
            holdings: [ether, usdc, AddLPFixture.rune()]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)

        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))
        viewModel.select(pool: try pool(AddLPFixture.ethPool, in: viewModel))
        viewModel.amountField.value = "0.5"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertEqual(viewModel.coin.ticker, "ETH")
        XCTAssertEqual(
            builder.toAddress,
            AddLPFixture.ethVault,
            "a native deposit goes to the inbound vault"
        )
        XCTAssertNotEqual(
            builder.toAddress,
            AddLPFixture.ethRouter,
            "signing a native transfer at the router contract is the bug"
        )
        XCTAssertNil(builder.approvalDecision, "a native deposit needs no approval")
    }

    // MARK: - Invalidation

    /// ⚠️ The mechanical guard behind both cases above: choosing a different
    /// pool throws the resolved destination away rather than carrying it over.
    func testSwitchingPoolsInvalidatesAPreviouslyResolvedDestination() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, usdc, AddLPFixture.rune()]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)

        viewModel.select(pool: try pool(AddLPFixture.ethPool, in: viewModel))
        viewModel.amountField.value = "0.5"
        _ = await viewModel.prepareTransactionBuilder()
        XCTAssertEqual(
            viewModel.destination,
            .inbound(asset: ether.toCoinMeta(), address: AddLPFixture.ethVault, requiresApproval: false)
        )

        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))

        XCTAssertEqual(viewModel.destination, .unresolved, "a resolved destination must not survive the asset change")
    }

    /// Even if a resolved answer somehow survived, it cannot be spent on
    /// another asset: the destination carries the asset it was resolved for, and
    /// `depositAddress(for:)` refuses anything else. This is the belt to the
    /// invalidation's braces.
    func testAResolvedDestinationRefusesADifferentAsset() {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let destination = LPDepositDestination.inbound(
            asset: usdc.toCoinMeta(),
            address: AddLPFixture.ethRouter,
            requiresApproval: true
        )

        XCTAssertEqual(destination.depositAddress(for: usdc), AddLPFixture.ethRouter)
        XCTAssertNil(destination.depositAddress(for: ether), "a router resolved for USDC is not ETH's destination")
    }

    /// An empty recipient is a legitimate answer for a protocol-native deposit,
    /// so a caller must not read emptiness as "unresolved". `nil` is the refusal
    /// and `""` is the answer.
    func testAnUnresolvedDestinationIsDistinctFromAnEmptyRecipient() {
        let rune = AddLPFixture.rune()

        XCTAssertNil(LPDepositDestination.unresolved.depositAddress(for: rune))
        XCTAssertEqual(
            LPDepositDestination.protocolNative(asset: rune.toCoinMeta()).depositAddress(for: rune),
            .empty
        )
    }

    // MARK: - Route health

    func testAPausedLPRouteProducesNoTransaction() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)],
            fetch: { _ in
                [AddLPFixture.inbound(
                    chain: "ETH",
                    address: AddLPFixture.ethVault,
                    router: AddLPFixture.ethRouter,
                    lpActionsPaused: true
                )]
            }
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        let builder = await viewModel.prepareTransactionBuilder()

        XCTAssertNil(builder, "THORChain rejects an LP add while LP actions are paused; the funds would be stranded")
        XCTAssertEqual(viewModel.destination, .lpActionsPaused(chain: "ETH"))
        XCTAssertNotNil(viewModel.blockingMessage)
    }

    func testAnERC20DepositWithNoRouterProducesNoTransaction() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(
            coin: usdc,
            holdings: [ether, usdc, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.usdcPool)],
            fetch: { _ in [AddLPFixture.inbound(chain: "ETH", address: AddLPFixture.ethVault, router: nil)] }
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "10"

        let built1 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built1)
        XCTAssertEqual(viewModel.destination, .routerNotAvailable(chain: "ETH"))
    }

    func testAnUnknownInboundChainProducesNoTransaction() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)],
            fetch: { _ in [] }
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        let built2 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built2)
        XCTAssertEqual(viewModel.destination, .inboundNotFound(chain: "ETH"))
    }

    /// The recipient is fetched with the cache bypassed on the build path.
    /// THORChain churns its inbound vaults, and a five-minute-old address can
    /// already have been retired by the time the user taps Continue.
    func testTheBuildPathBypassesTheInboundCache() async throws {
        var bypassFlags: [Bool] = []
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)],
            fetch: { bypass in
                bypassFlags.append(bypass)
                return AddLPFixture.healthyInbounds()
            }
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        _ = await viewModel.prepareTransactionBuilder()

        XCTAssertTrue(bypassFlags.contains(true), "the transaction's own read must not be served from the cache")
    }

    // MARK: - Amount

    /// ⚠️ `NumberFormatter` reads `1,5` as fifteen in `en_US` rather than
    /// refusing it. On an LP deposit that is a ten-times send from a paste.
    func testACommaDecimalAmountIsRefusedInADotDecimalLocale() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "1,5"

        let built3 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built3, "1,5 must not be read as 15 ETH")
    }

    /// The mirror image: a `de_DE` user's `1,5` is one and a half, and their
    /// `1.5` is the ambiguous one.
    func testACommaDecimalAmountIsAcceptedInACommaDecimalLocale() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)],
            locale: Locale(identifier: "de_DE")
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "1,5"

        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)
        XCTAssertEqual(builder.buildSendTransaction(vault: .example).amountInRaw, BigInt("1500000000000000000"))
    }

    func testAnAmountOverTheBalanceProducesNoTransaction() async throws {
        let ether = AddLPFixture.ether(rawBalance: "1000000000000000000")
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "2"

        let built4 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built4)
    }

    func testAZeroAmountProducesNoTransaction() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [AddLPFixture.pool(AddLPFixture.ethPool)]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0"

        let built5 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built5)
    }

    /// An amount typed against one asset's balance and ticker must not be
    /// carried over to another. `100` USDC and `100` ETH are the same digits and
    /// nothing else.
    func testChangingThePoolClearsTheAmount() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(coin: ether, holdings: [ether, usdc, AddLPFixture.rune()])
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        viewModel.select(pool: try pool(AddLPFixture.usdcPool, in: viewModel))

        XCTAssertEqual(viewModel.amountField.value, .empty)
    }

    // MARK: - Submission gates

    func testAStagedPoolBuildsOnlyWithAPairedThorchainAddress() async throws {
        let ether = AddLPFixture.ether()
        let viewModel = makeChainViewModel(
            coin: ether,
            holdings: [ether, AddLPFixture.rune()],
            pools: [pool(AddLPFixture.ethPool, status: "Staged")]
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertEqual(viewModel.selectedPool?.thorchainAsset, AddLPFixture.ethPool)
        XCTAssertEqual(builder.memo, "+:\(AddLPFixture.ethPool):\(AddLPFixture.thorAddress)")
    }

    func testAStagedPoolWithNoPairedThorchainAddressDoesNotBuildAnAsymmetricMemo() async throws {
        let ether = AddLPFixture.ether()
        let rune = AddLPFixture.rune()
        let vault = FunctionActionFixture.makeVault(coins: [ether, rune])
        let viewModel = AddLPTransactionViewModel(
            coin: ether,
            pairedCoin: nil,
            protocolChain: .thorChain,
            poolSource: .chosen,
            vault: vault,
            prefillsFullBalance: false,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [self.pool(AddLPFixture.ethPool, status: "Staged")] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        let built = await viewModel.prepareTransactionBuilder()

        XCTAssertTrue(viewModel.isThorchainEnabled, "RUNE is enabled, but the paired memo address is absent")
        XCTAssertFalse(viewModel.hasThorchainPairedAddress)
        XCTAssertNil(built, "staged pool adds must not degrade into `+:POOL` asymmetric deposits")
        XCTAssertEqual(viewModel.blockingMessage, "thorChainNotEnabledForLP".localized)
    }

    /// A THORChain pool credits a RUNE account the memo names. Without one,
    /// `+:POOL` alone is an asymmetric asset-only deposit — a different
    /// operation from the one the user asked for.
    func testAVaultWithoutRuneCannotDeposit() async throws {
        let ether = AddLPFixture.ether()
        let vault = FunctionActionFixture.makeVault(coins: [ether])
        let viewModel = AddLPTransactionViewModel(
            coin: ether,
            pairedCoin: nil,
            protocolChain: .thorChain,
            poolSource: .chosen,
            vault: vault,
            prefillsFullBalance: false,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [AddLPFixture.pool(AddLPFixture.ethPool)] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        XCTAssertFalse(viewModel.isThorchainEnabled)
        let built6 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built6)
    }

    /// The form opens before a pool is chosen, and nothing can be built until
    /// one is.
    func testNoPoolMeansNoTransaction() async throws {
        let ether = AddLPFixture.ether()
        let usdc = AddLPFixture.usdc()
        let viewModel = makeChainViewModel(coin: ether, holdings: [ether, usdc, AddLPFixture.rune()])
        viewModel.onLoad()
        try await awaitPools(viewModel)
        viewModel.amountField.value = "0.5"

        XCTAssertNil(viewModel.selectedPool, "two pools on offer, so neither is auto-selected")
        let built7 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built7)
    }

    /// A chain offering exactly one depositable pool has nothing to ask.
    func testASinglePoolIsSelectedAutomatically() async throws {
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [bitcoin, AddLPFixture.rune()])
        let viewModel = AddLPTransactionViewModel(
            coin: bitcoin,
            pairedCoin: vault.nativeCoin(for: .thorChain),
            protocolChain: .thorChain,
            poolSource: .chosen,
            vault: vault,
            prefillsFullBalance: false,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [AddLPFixture.pool(AddLPFixture.btcPool)] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        try await awaitPools(viewModel)

        XCTAssertEqual(viewModel.selectedPool?.thorchainAsset, AddLPFixture.btcPool)
        XCTAssertEqual(viewModel.poolName, AddLPFixture.btcPool)
    }

    // MARK: - The DeFi tab's entry point

    /// Unchanged behaviour for the caller that exists today: a THORChain
    /// position deposits RUNE, pairs the L1 address, and names no recipient
    /// because it rides a `MsgDeposit`.
    func testAPositionDepositsTheProtocolSideByDefault() async throws {
        let rune = AddLPFixture.rune()
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [rune, bitcoin])
        let position = LPPosition(
            coin1: rune.toCoinMeta(),
            coin1Amount: 10,
            coin2: bitcoin.toCoinMeta(),
            coin2Amount: 1,
            poolName: AddLPFixture.btcPool,
            poolUnits: "1",
            apr: 0,
            vault: vault
        )

        let viewModel = AddLPTransactionViewModel.position(
            coin1: rune,
            coin2: bitcoin,
            side: .coin1,
            position: position,
            vault: vault,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            depositReads: AddLPFixture.openPoolReads
        )
        viewModel.onLoad()
        viewModel.amountField.value = "1"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertEqual(viewModel.coin.ticker, "RUNE")
        XCTAssertFalse(viewModel.showsPoolPicker, "the card the user tapped already decided the pool")
        XCTAssertEqual(builder.memo, "+:\(AddLPFixture.btcPool):\(FunctionActionFixture.btcAddress)")
        XCTAssertEqual(builder.toAddress, .empty, "a RUNE-side deposit rides a MsgDeposit")
        XCTAssertFalse(
            builder.buildSendTransaction(vault: vault).sendMaxAmount,
            "the 100% pre-fill is a convenience, not a send-max — it changes how a UTXO tx is planned"
        )
    }

    /// `sendMaxAmount` follows a percentage the USER tapped, exactly as it did
    /// before the migration.
    func testTappingOneHundredPercentIsASendMax() async throws {
        let rune = AddLPFixture.rune()
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [rune, bitcoin])
        let position = LPPosition(
            coin1: rune.toCoinMeta(),
            coin1Amount: 10,
            coin2: bitcoin.toCoinMeta(),
            coin2Amount: 1,
            poolName: AddLPFixture.btcPool,
            poolUnits: "1",
            apr: 0,
            vault: vault
        )

        let viewModel = AddLPTransactionViewModel.position(
            coin1: rune,
            coin2: bitcoin,
            side: .coin1,
            position: position,
            vault: vault,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            depositReads: AddLPFixture.openPoolReads
        )
        viewModel.onLoad()
        viewModel.onPercentage(100)
        viewModel.amountField.value = "1"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertTrue(builder.buildSendTransaction(vault: vault).sendMaxAmount)
    }

    /// ⚠️ The generalisation the intent gained: the L1 side of the same
    /// position is now depositable, and it resolves the L1 inbound vault rather
    /// than inheriting the protocol side's empty recipient.
    func testAPositionCanDepositTheL1Side() async throws {
        let rune = AddLPFixture.rune()
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [rune, bitcoin])
        let position = LPPosition(
            coin1: rune.toCoinMeta(),
            coin1Amount: 10,
            coin2: bitcoin.toCoinMeta(),
            coin2Amount: 1,
            poolName: AddLPFixture.btcPool,
            poolUnits: "1",
            apr: 0,
            vault: vault
        )

        let viewModel = AddLPTransactionViewModel(
            coin: bitcoin,
            pairedCoin: rune,
            protocolChain: .thorChain,
            poolSource: .fixed(pool: position.poolName),
            vault: vault,
            prefillsFullBalance: true,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [] },
            depositReads: AddLPFixture.openPoolReads,
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        viewModel.amountField.value = "0.5"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertEqual(builder.toAddress, AddLPFixture.btcVault)
        XCTAssertEqual(builder.memo, "+:\(AddLPFixture.btcPool):\(FunctionActionFixture.thorAddress)")
    }

    /// ⚠️ Fail closed. Only THORChain's inbound vaults are read here, so an
    /// L1-side deposit into a MayaChain pool must refuse rather than send funds
    /// to a vault that has never heard of the memo.
    func testAnL1SideMayachainDepositFailsClosed() async throws {
        let cacao = FunctionActionFixture.makeCoin(
            .mayaChain,
            ticker: "CACAO",
            decimals: 10,
            isNative: true,
            address: FunctionActionFixture.mayaAddress
        )
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [cacao, bitcoin])

        let viewModel = AddLPTransactionViewModel(
            coin: bitcoin,
            pairedCoin: cacao,
            protocolChain: .mayaChain,
            poolSource: .fixed(pool: AddLPFixture.btcPool),
            vault: vault,
            prefillsFullBalance: true,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        viewModel.amountField.value = "0.5"

        let built8 = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built8)
        XCTAssertEqual(viewModel.destination, .unsupportedProtocol)
    }

    /// A MayaChain deposit credits the depositing address itself, so the memo
    /// carries no paired address.
    func testAMayachainPositionDepositTakesNoPairedAddress() async throws {
        let cacao = FunctionActionFixture.makeCoin(
            .mayaChain,
            ticker: "CACAO",
            decimals: 10,
            isNative: true,
            rawBalance: "100000000000",
            address: FunctionActionFixture.mayaAddress
        )
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [cacao, bitcoin])

        let viewModel = AddLPTransactionViewModel(
            coin: cacao,
            pairedCoin: bitcoin,
            protocolChain: .mayaChain,
            poolSource: .fixed(pool: AddLPFixture.btcPool),
            vault: vault,
            prefillsFullBalance: true,
            resolveInboundAddresses: AddLPFixture.healthyFetch,
            fetchPools: { [] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        viewModel.amountField.value = "1"
        let built = await viewModel.prepareTransactionBuilder()
        let builder = try XCTUnwrap(built)

        XCTAssertNil(viewModel.pairedAddress)
        XCTAssertEqual(builder.memo, "+:\(AddLPFixture.btcPool)")
        XCTAssertEqual(builder.toAddress, .empty)
        XCTAssertTrue(viewModel.showAsymmetricDepositInfo)
    }

    // MARK: - Deposits and withdraws THORChain would refund

    private func position(
        coin1: Coin,
        coin2: Coin,
        pool: String,
        vault: Vault
    ) -> LPPosition {
        LPPosition(
            coin1: coin1.toCoinMeta(),
            coin1Amount: 10,
            coin2: coin2.toCoinMeta(),
            coin2Amount: 1,
            poolName: pool,
            poolUnits: "1",
            apr: 0,
            vault: vault
        )
    }

    private func positionViewModel(
        coin1: Coin,
        coin2: Coin,
        pool: String,
        side: LPDepositSide,
        inbounds: [InboundAddress] = AddLPFixture.healthyInbounds(),
        reads: ThorchainLPDepositReads = AddLPFixture.openPoolReads
    ) -> AddLPTransactionViewModel {
        let vault = FunctionActionFixture.makeVault(coins: [coin1, coin2])
        return AddLPTransactionViewModel.position(
            coin1: coin1,
            coin2: coin2,
            side: side,
            position: position(coin1: coin1, coin2: coin2, pool: pool, vault: vault),
            vault: vault,
            resolveInboundAddresses: { _ in inbounds },
            depositReads: reads
        )
    }

    private func removeViewModel(
        pool: String,
        reads: ThorchainLPDepositReads = AddLPFixture.openPoolReads
    ) -> (RemoveLPTransactionViewModel, Vault) {
        let rune = AddLPFixture.rune()
        let other = pool.hasPrefix("THOR.") ? FunctionActionFixture.makeTCY() : AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [rune, other])
        let viewModel = RemoveLPTransactionViewModel(
            coin: rune,
            vault: vault,
            position: position(coin1: rune, coin2: other, pool: pool, vault: vault),
            reads: reads
        )
        viewModel.onLoad()
        return (viewModel, vault)
    }

    /// thornode refunds a paired add whose addresses the vault's record has
    /// already fixed otherwise (`errAddLiquidityMismatchAddr`).
    func testPairingFollowsTheVaultsLPRecord() throws {
        let rune = "thor1vault"
        let asset = "bc1qvault"
        func refusal(_ record: THORChainLiquidityProviderResponse) -> String? {
            ThorchainLPDepositChecks.pairingRefusal(record: record, runeAddress: rune, assetAddress: asset, pool: "BTC.BTC")
        }
        let noAssetAddress = String(format: "addLpPositionHasNoAssetAddress".localized, "BTC.BTC")
        let pairedElsewhere = String(format: "addLpPositionPairedElsewhere".localized, "BTC.BTC")
        let pendingMismatch = String(format: "addLpPendingAddressMismatch".localized, "BTC.BTC")

        XCTAssertNil(refusal(try AddLPFixture.liquidityProvider(rune: nil, asset: rune, units: "0")), "no record")
        XCTAssertNil(refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: "BC1QVAULT", units: "10")))
        XCTAssertEqual(refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: nil, units: "10")), noAssetAddress)
        XCTAssertEqual(refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: "", units: "10")), noAssetAddress)
        XCTAssertEqual(refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: "bc1qother", units: "10")), pairedElsewhere)
        XCTAssertNil(refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: asset, units: "0", pendingRune: "5")))
        XCTAssertEqual(
            refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: "bc1qother", units: "0", pendingRune: "5")),
            pendingMismatch
        )
        XCTAssertEqual(
            refusal(try AddLPFixture.liquidityProvider(rune: rune, asset: nil, units: "0", pendingAsset: "5")),
            pendingMismatch
        )
    }

    func testThePoolDepositPauseMimirKeyNamesThePool() {
        XCTAssertEqual(ThorchainLPDepositChecks.depositPauseMimirKey(for: "BTC.BTC"), "PAUSELPDEPOSIT-BTC-BTC")
        XCTAssertEqual(
            ThorchainLPDepositChecks.depositPauseMimirKey(for: "eth.usdt-0xdac17f958d2ee523a2206206994597c13d831ec7"),
            "PAUSELPDEPOSIT-ETH-USDT-0XDAC17F958D2EE523A2206206994597C13D831EC7"
        )
    }

    /// thornode reports the dust threshold at 1e8 whatever the coin's decimals.
    func testTheDustThresholdIsRescaledToTheCoinsDecimals() {
        XCTAssertEqual(ThorchainLPDepositChecks.rescaledDustThreshold(1000, toDecimals: 8), 1000)
        XCTAssertEqual(ThorchainLPDepositChecks.rescaledDustThreshold(1000, toDecimals: 18), BigInt("10000000000000"))
        XCTAssertEqual(ThorchainLPDepositChecks.rescaledDustThreshold(100_000_000, toDecimals: 6), 1_000_000)
        XCTAssertEqual(ThorchainLPDepositChecks.rescaledDustThreshold(150, toDecimals: 6), 2, "rounded up, not down")
    }

    func testARuneDepositIsRefusedWhileThePoolsChainHasLPPaused() async {
        let viewModel = positionViewModel(
            coin1: AddLPFixture.rune(),
            coin2: AddLPFixture.bitcoin(),
            pool: AddLPFixture.btcPool,
            side: .coin1,
            inbounds: [AddLPFixture.inbound(chain: "BTC", address: AddLPFixture.btcVault, router: nil, lpActionsPaused: true)]
        )
        viewModel.onLoad()
        viewModel.amountField.value = "1"

        let built = await viewModel.prepareTransactionBuilder()

        XCTAssertNil(built)
        XCTAssertEqual(viewModel.destination, .lpActionsPaused(chain: "BTC"))
    }

    func testAPoolDepositPauseRefusesBothSides() async {
        let reads = AddLPFixture.reads(mimir: ["PAUSELPDEPOSIT-BTC-BTC": 1])
        for side in [LPDepositSide.coin1, .coin2] {
            let viewModel = positionViewModel(
                coin1: AddLPFixture.rune(),
                coin2: AddLPFixture.bitcoin(),
                pool: AddLPFixture.btcPool,
                side: side,
                reads: reads
            )
            viewModel.onLoad()
            viewModel.amountField.value = "0.5"

            let built = await viewModel.prepareTransactionBuilder()

            XCTAssertNil(built, "\(side)")
            XCTAssertEqual(viewModel.blockingMessage, String(format: "addLpPoolDepositsPaused".localized, "BTC.BTC"))
        }
    }

    /// THORChain's own pools have no inbound address; their halt and LP pause
    /// come from mimir, and neither side is an L1 transfer with a dust floor.
    func testAThorchainPoolDepositReadsItsPauseFromMimir() async throws {
        for side in [LPDepositSide.coin1, .coin2] {
            for key in ["PAUSELP", "PAUSELPTHOR", "HALTCHAINGLOBAL", "HALTTHORCHAIN", "SOLVENCYHALTTHORCHAIN", "HALTTRADING", "HALTTCYTRADING"] {
                let paused = positionViewModel(
                    coin1: AddLPFixture.rune(),
                    coin2: FunctionActionFixture.makeTCY(),
                    pool: "THOR.TCY",
                    side: side,
                    reads: AddLPFixture.reads(mimir: [key: 1])
                )
                paused.onLoad()
                paused.amountField.value = "1"
                let refused = await paused.prepareTransactionBuilder()
                XCTAssertNil(refused, "\(side) \(key)")
                XCTAssertEqual(paused.blockingMessage, String(format: "addLpPoolDepositsPaused".localized, "THOR.TCY"))
            }

            let open = positionViewModel(
                coin1: AddLPFixture.rune(),
                coin2: FunctionActionFixture.makeTCY(),
                pool: "THOR.TCY",
                side: side,
                inbounds: [AddLPFixture.inbound(chain: "THOR", address: "unused", dustThreshold: "100000000000")]
            )
            open.onLoad()
            open.amountField.value = "1"
            let built = await open.prepareTransactionBuilder()
            let builder = try XCTUnwrap(built, "\(side)")
            XCTAssertEqual(builder.toAddress, .empty, "a THORChain-native deposit rides a MsgDeposit")
        }
    }

    func testAnAssetDepositBelowTheDustThresholdIsRefused() async throws {
        let inbounds = [AddLPFixture.inbound(chain: "BTC", address: AddLPFixture.btcVault, dustThreshold: "1000")]
        let viewModel = positionViewModel(
            coin1: AddLPFixture.rune(),
            coin2: AddLPFixture.bitcoin(),
            pool: AddLPFixture.btcPool,
            side: .coin2,
            inbounds: inbounds
        )
        viewModel.onLoad()

        viewModel.amountField.value = "0.00000999"
        let refused = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(refused)
        XCTAssertNotNil(viewModel.depositRefusal)

        viewModel.amountField.value = "0.00001"
        let built = await viewModel.prepareTransactionBuilder()
        XCTAssertNotNil(built, "the threshold itself is credited")
    }

    func testAFailedReadRefusesTheDeposit() async {
        struct ReadFailed: Error {}
        let reads = ThorchainLPDepositReads(
            mimir: { _ in throw ReadFailed() },
            liquidityProvider: AddLPFixture.openPoolReads.liquidityProvider,
            blockHeight: AddLPFixture.openPoolReads.blockHeight
        )
        let viewModel = positionViewModel(
            coin1: AddLPFixture.rune(),
            coin2: AddLPFixture.bitcoin(),
            pool: AddLPFixture.btcPool,
            side: .coin1,
            reads: reads
        )
        viewModel.onLoad()
        viewModel.amountField.value = "1"

        let built = await viewModel.prepareTransactionBuilder()

        XCTAssertNil(built)
        XCTAssertEqual(viewModel.blockingMessage, "addLpChecksUnavailable".localized)
    }

    /// A MayaChain deposit has nothing to read from THORChain, so a THORChain
    /// outage must not stall it.
    func testAMayachainDepositReadsNoThorchainInbound() async throws {
        let cacao = FunctionActionFixture.makeCoin(
            .mayaChain,
            ticker: "CACAO",
            decimals: 10,
            isNative: true,
            rawBalance: "100000000000",
            address: FunctionActionFixture.mayaAddress
        )
        let bitcoin = AddLPFixture.bitcoin()
        let vault = FunctionActionFixture.makeVault(coins: [cacao, bitcoin])
        var inboundReads = 0
        let viewModel = AddLPTransactionViewModel(
            coin: cacao,
            pairedCoin: bitcoin,
            protocolChain: .mayaChain,
            poolSource: .fixed(pool: AddLPFixture.btcPool),
            vault: vault,
            prefillsFullBalance: true,
            resolveInboundAddresses: { _ in
                inboundReads += 1
                return AddLPFixture.healthyInbounds()
            },
            fetchPools: { [] },
            locale: Locale(identifier: "en_US")
        )
        viewModel.onLoad()
        viewModel.amountField.value = "1"

        let built = await viewModel.prepareTransactionBuilder()

        XCTAssertNotNil(built)
        XCTAssertEqual(inboundReads, 0)
    }

    func testAWithdrawIsRefusedWhileThePoolsChainHasLPPausedAndAttachesNoRune() async throws {
        for key in ["PAUSELP", "PAUSELPBTC", "HALTCHAINGLOBAL", "HALTBTCCHAIN", "SOLVENCYHALTBTCCHAIN"] {
            let (paused, _) = removeViewModel(pool: AddLPFixture.btcPool, reads: AddLPFixture.reads(mimir: [key: 1]))
            let refused = await paused.prepareTransactionBuilder()
            XCTAssertNil(refused, key)
            XCTAssertEqual(paused.withdrawRefusal, String(format: "inboundPaused".localized, "BTC"))
        }

        let (open, vault) = removeViewModel(pool: AddLPFixture.btcPool)
        let built = await open.prepareTransactionBuilder()
        let transaction = try XCTUnwrap(built).buildSendTransaction(vault: vault)
        XCTAssertEqual(transaction.amountInRaw, 0, "thornode gives any RUNE a withdraw carries to the reserve")
        XCTAssertEqual(transaction.memo, "-:BTC.BTC:10000")
    }

    /// thornode pauses chains until `NodePauseChainGlobal`'s height and halts
    /// from every other key's height on.
    func testAWithdrawReadsHaltsAgainstTheBlockHeight() async {
        let height = AddLPFixture.blockHeight
        let cases: [([String: Int], Bool)] = [
            (["NODEPAUSECHAINGLOBAL": height], true),
            (["NODEPAUSECHAINGLOBAL": height - 1], false),
            (["HALTBTCCHAIN": height], true),
            (["HALTBTCCHAIN": height + 1], false)
        ]
        for (mimir, isRefused) in cases {
            let (viewModel, _) = removeViewModel(pool: AddLPFixture.btcPool, reads: AddLPFixture.reads(mimir: mimir))
            let built = await viewModel.prepareTransactionBuilder()
            XCTAssertEqual(built == nil, isRefused, "\(mimir)")
        }
    }

    func testAFailedReadRefusesTheWithdraw() async {
        struct ReadFailed: Error {}
        let reads = ThorchainLPDepositReads(
            mimir: { _ in throw ReadFailed() },
            liquidityProvider: AddLPFixture.openPoolReads.liquidityProvider,
            blockHeight: AddLPFixture.openPoolReads.blockHeight
        )
        let (viewModel, _) = removeViewModel(pool: AddLPFixture.btcPool, reads: reads)
        let built = await viewModel.prepareTransactionBuilder()
        XCTAssertNil(built)
        XCTAssertEqual(viewModel.withdrawRefusal, "removeLpChecksUnavailable".localized)
    }

    func testAWithdrawFromAPoolIdWithNoChainIsRefused() async {
        for pool in ["ETH", ".ETH"] {
            let (viewModel, _) = removeViewModel(pool: pool)
            let built = await viewModel.prepareTransactionBuilder()
            XCTAssertNil(built, pool)
            XCTAssertEqual(viewModel.withdrawRefusal, "removeLpChecksUnavailable".localized, pool)
        }
    }

    /// `IsTradingHalt`: THOR.TCY has its own trading halt, other THORChain pools
    /// stop on THORChain's.
    func testEachThorchainPoolReadsItsOwnTradingHalt() {
        let tcy = ThorchainLPDepositChecks.thorchainPoolDepositPauseKeys(pool: "THOR.TCY")
        let ruji = ThorchainLPDepositChecks.thorchainPoolDepositPauseKeys(pool: "THOR.RUJI")
        XCTAssertTrue(tcy.contains("HALTTCYTRADING"))
        XCTAssertFalse(tcy.contains("HALTTHORTRADING"))
        XCTAssertTrue(ruji.contains("HALTTHORTRADING"))
        XCTAssertFalse(ruji.contains("HALTTCYTRADING"))
        XCTAssertTrue(tcy.contains("HALTTRADING") && ruji.contains("HALTTRADING"))
    }

    /// thornode's withdraw handler checks no trading halt (`handler_withdraw.go`).
    func testATradingHaltDoesNotRefuseAWithdraw() async throws {
        let (viewModel, _) = removeViewModel(
            pool: AddLPFixture.btcPool,
            reads: AddLPFixture.reads(mimir: ["HALTTRADING": 1, "HALTBTCTRADING": 1])
        )
        let built = await viewModel.prepareTransactionBuilder()
        XCTAssertNotNil(built)
        XCTAssertNil(viewModel.withdrawRefusal)
    }

    func testAThorchainPoolWithdrawReadsItsPauseFromMimir() async throws {
        let (paused, _) = removeViewModel(pool: "THOR.TCY", reads: AddLPFixture.reads(mimir: ["PAUSELPTHOR": 1]))
        let refused = await paused.prepareTransactionBuilder()
        XCTAssertNil(refused)
        XCTAssertEqual(paused.withdrawRefusal, String(format: "inboundPaused".localized, "THOR"))

        let (open, vault) = removeViewModel(pool: "THOR.TCY")
        let built = await open.prepareTransactionBuilder()
        XCTAssertEqual(try XCTUnwrap(built).buildSendTransaction(vault: vault).amountInRaw, 0)
    }
}
