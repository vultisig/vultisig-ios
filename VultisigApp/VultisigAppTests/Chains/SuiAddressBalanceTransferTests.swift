//
//  SuiAddressBalanceTransferTests.swift
//  VultisigAppTests
//
//  Pins the SIP-58 address-balance send built by WalletCore: exact BCS against
//  two golden vectors that passed mainnet `simulateTransaction` (status SUCCESS,
//  2026-12-05, graphql.mainnet.sui.io), the owned-coin + withdrawal shape the
//  verify-screen parser reads, and the Join review's fail-closed shape.
//

@testable import VultisigApp
import BigInt
import WalletCore
import XCTest

final class SuiAddressBalanceTransferTests: XCTestCase {

    private static let sender = "0x000000000000000000000000000000000000000000000000000000000000000a"
    private static let recipient = "0x0000000000000000000000000000000000000000000000000000000000000001"
    private static let usdc = "0xdba34672e30cb065b1f93e3ab55318768fd6fef66c15942c9f7cb846e2f900e7::usdc::USDC"
    private static let nativeLong = "0x0000000000000000000000000000000000000000000000000000000000000002::sui::SUI"
    private static let gasBudget = BigInt(3_000_000)
    private static let context = SuiAddressBalanceContext(
        chainIdentifier: "4btiuiMPvEENsttpZC7CZ53DruC3MAgfznDbASZ7DR6S",
        epoch: 1332,
        suiAddressBalance: BigInt(5_132_053_728),
        coinAddressBalance: BigInt(5_132_053_728)
    )

    // Synthetic golden vectors (sender = 0x...0a, recipient = 0x...01): 0 owned coins,
    // gas from the SUI address balance, ValidDuring [1332, 1333], nonce 12345678.
    private static let goldenSuiSend =
        "AAACAgAAypo7AAAAAAAHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIDc3VpA1NVSQAAACAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIEY29pbgxyZWRlZW1fZnVuZHMBBwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACA3N1aQNTVUkAAQEAAAEBAgAAAQEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAApkAAAAAAAAAMDGLQAAAAAAAgE0BQAAAAAAAAE1BQAAAAAAAAAAIDWDSorBfKSPsUrI+ZwXyYdH6V3QcpSuQaRrOCJGpEmbTmG8AA=="
    private static let goldenUsdcSend =
        "AAACAgBAQg8AAAAAAAAH26NGcuMMsGWx+T46tVMYdo/W/vZsFZQsn3y4RuL5AOcEdXNkYwRVU0RDAAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgRjb2luDHJlZGVlbV9mdW5kcwEH26NGcuMMsGWx+T46tVMYdo/W/vZsFZQsn3y4RuL5AOcEdXNkYwRVU0RDAAEBAAABAQIAAAEBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKZAAAAAAAAADAxi0AAAAAAAIBNAUAAAAAAAABNQUAAAAAAAAAACA1g0qKwXykj7FKyPmcF8mHR+ld0HKUrkGkazgiRqRJm05hvAA="

    // MARK: - Golden vectors

    func testNativeAddressBalanceSendMatchesGoldenVector() throws {
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [],
            isNativeToken: true,
            contractAddress: "",
            amount: BigInt(1_000_000_000),
            gasBudget: Self.gasBudget,
            context: Self.context
        )
        XCTAssertEqual(plan.withdrawal, BigInt(1_000_000_000))
        XCTAssertNil(plan.gasCoin)

        let bytes = try encode(plan, amount: BigInt(1_000_000_000))
        XCTAssertEqual(bytes.base64EncodedString(), Self.goldenSuiSend)
    }

    func testTokenAddressBalanceSendMatchesGoldenVector() throws {
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(coinAddressBalance: BigInt(500_000_000))
        )
        XCTAssertEqual(plan.withdrawal, BigInt(1_000_000))
        XCTAssertNil(plan.gasCoin)

        let bytes = try encode(plan, amount: BigInt(1_000_000))
        XCTAssertEqual(bytes.base64EncodedString(), Self.goldenUsdcSend)
    }

    // MARK: - WalletCore round trip

    /// WalletCore's two-merge shape (`MergeCoins(target, [Input])`, `redeem_funds`,
    /// `MergeCoins(target, [Result(1)])`, split, transfer) must stay readable to co-signers.
    func testOwnedCoinsPlusWithdrawalDecodeAsTheSignedTransfer() throws {
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [
                coinObject(type: Self.nativeLong, id: 0xa1, balance: "400000000"),
                coinObject(type: Self.nativeLong, id: 0xa2, balance: "200000000")
            ],
            isNativeToken: true,
            contractAddress: "",
            amount: BigInt(1_000_000_000),
            gasBudget: Self.gasBudget,
            context: Self.context
        )
        XCTAssertEqual(plan.withdrawal, BigInt(400_000_000))

        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(
            base64TransactionData: try encode(plan, amount: BigInt(1_000_000_000)).base64EncodedString()
        ))
        XCTAssertEqual(summary.commands, [
            .mergeCoins(destination: .input(index: 0), sources: [.input(index: 1)]),
            .moveCall(
                package: objectId(0x02),
                module: "coin",
                function: "redeem_funds",
                typeArguments: [Self.nativeLong],
                arguments: [.input(index: 2)]
            ),
            .mergeCoins(destination: .input(index: 0), sources: [.result(index: 1)]),
            .splitCoins(coin: .input(index: 0), amounts: [.input(index: 3)]),
            .transferObjects(objects: [.nestedResult(commandIndex: 3, resultIndex: 0)], address: .input(index: 4))
        ])
        XCTAssertEqual(summary.gasPaymentCount, 0)

        let sui = Coin(asset: TokensStore.Token.suiSUI, address: Self.sender, hexPublicKey: "")
        let transfer = try XCTUnwrap(summary.singleTransfer(for: sui))
        XCTAssertEqual(transfer.recipient, Self.recipient)
        XCTAssertEqual(transfer.amount, 1_000_000_000)
        XCTAssertNil(summary.singleTransfer(for: usdcCoin()), "the withdrawal proves SUI, not USDC")
    }

    // MARK: - Join review

    /// Owned token objects cover the amount and gas comes from the SUI address
    /// balance: no `FundsWithdrawal` proves the split coin's type, so co-signers
    /// get no recipient or amount rather than an unproven one.
    func testJoinReviewShowsNoTransferWhenOwnedCoinsCoverTheAmount() throws {
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [coinObject(type: Self.usdc, id: 0xb2, balance: "5000000")],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(coinAddressBalance: .zero)
        )
        XCTAssertEqual(plan.withdrawal, .zero)
        XCTAssertNil(plan.gasCoin)

        let unsignedTxMsg = try encode(plan, amount: BigInt(1_000_000)).base64EncodedString()
        let payload = KeysignPayload(
            coin: usdcCoin(),
            toAddress: Self.recipient,
            toAmount: BigInt(1_000_000),
            chainSpecific: .Sui(referenceGasPrice: 100, coins: [], gasBudget: Self.gasBudget),
            utxos: [],
            memo: nil,
            swapPayload: nil,
            approvePayload: nil,
            vaultPubKeyECDSA: "",
            vaultLocalPartyID: "",
            libType: "",
            wasmExecuteContractPayload: nil,
            tronTransferContractPayload: nil,
            tronTriggerSmartContractPayload: nil,
            tronTransferAssetContractPayload: nil,
            qbtcClaimPayload: nil,
            isQbtcClaim: false,
            skipBroadcast: false,
            signData: .signSui(SignSui(unsignedTxMsg: unsignedTxMsg))
        )
        XCTAssertNotNil(SuiTransactionDataParser.parse(base64TransactionData: unsignedTxMsg))
        XCTAssertNil(JoinKeysignReviewPresentation.signedTransfer(of: payload))
    }

    /// When address balance is below the gas cost (e.g. leftover gas margin after
    /// a previous MAX send), a native gas coin funds both gas and the transfer
    /// alongside the address-balance withdrawal.
    func testNativeSendWithGasCoinAndSubGasAddressBalanceRoundTrips() throws {
        let gasBudget = BigInt(2_387_400)
        let addressBalance = BigInt(1_299_301)
        let sendAmount = BigInt(3_999_610_769)
        let ctx = SuiAddressBalanceContext(
            chainIdentifier: Self.context.chainIdentifier,
            epoch: Self.context.epoch,
            suiAddressBalance: addressBalance,
            coinAddressBalance: addressBalance
        )
        let gasCoin = coinObject(type: Self.nativeLong, id: 0xd1, balance: "4000698868")
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [gasCoin],
            isNativeToken: true,
            contractAddress: "",
            amount: sendAmount,
            gasBudget: gasBudget,
            context: ctx
        )
        XCTAssertEqual(plan.gasCoin?["objectID"], objectId(0xd1))
        XCTAssertTrue(plan.ownedCoins.isEmpty)
        XCTAssertEqual(plan.withdrawal, addressBalance)

        let bytes = try SuiAddressBalanceTransfer.transactionData(
            plan: plan,
            sender: Self.sender,
            recipient: Self.recipient,
            amount: sendAmount,
            referenceGasPrice: 100,
            gasBudget: gasBudget,
            context: ctx,
            nonce: 12_345_678
        )
        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(base64TransactionData: bytes.base64EncodedString()))
        XCTAssertEqual(summary.gasPaymentCount, 1)
        let sui = Coin(asset: TokensStore.Token.suiSUI, address: Self.sender, hexPublicKey: "")
        let transfer = try XCTUnwrap(summary.singleTransfer(for: sui))
        XCTAssertEqual(transfer.recipient, Self.recipient)
        XCTAssertEqual(transfer.amount, 3_999_610_769)
    }

    // MARK: - Helpers

    private func encode(_ plan: SuiAddressBalancePlan, amount: BigInt) throws -> Data {
        try SuiAddressBalanceTransfer.transactionData(
            plan: plan,
            sender: Self.sender,
            recipient: Self.recipient,
            amount: amount,
            referenceGasPrice: 100,
            gasBudget: Self.gasBudget,
            context: Self.context,
            nonce: 12_345_678
        )
    }

    private func usdcCoin() -> Coin {
        let coin = Coin(
            asset: CoinMeta.make(chain: .sui, ticker: "USDC", decimals: 6, isNativeToken: false),
            address: Self.sender,
            hexPublicKey: ""
        )
        coin.contractAddress = Self.usdc
        return coin
    }

    private func context(coinAddressBalance: BigInt) -> SuiAddressBalanceContext {
        SuiAddressBalanceContext(
            chainIdentifier: Self.context.chainIdentifier,
            epoch: Self.context.epoch,
            suiAddressBalance: Self.context.suiAddressBalance,
            coinAddressBalance: coinAddressBalance
        )
    }

    private func objectId(_ lastByte: UInt8) -> String {
        "0x" + String(repeating: "0", count: 62) + String(format: "%02x", lastByte)
    }

    private func coinObject(type: String, id: UInt8, balance: String) -> [String: String] {
        [
            "objectID": objectId(id),
            "version": "7",
            "objectDigest": Base58.encodeNoCheck(data: Data(repeating: id, count: 32)),
            "balance": balance,
            "coinType": type
        ]
    }
}
