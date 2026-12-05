//
//  SuiAddressBalanceTransferTests.swift
//  VultisigAppTests
//
//  Pins the SIP-58 address-balance send: exact BCS against two golden vectors
//  that passed mainnet `simulateTransaction` (status SUCCESS, 2026-12-05,
//  graphql.mainnet.sui.io), the owned-coin + address-balance mixes, the
//  underfunded gates, and the verify-screen parser.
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

    // MARK: - Owned coins + address balance

    func testNativeMixedSendMergesOwnedCoinWithWithdrawnShortfall() throws {
        let owned = coinObject(type: Self.nativeLong, id: 0xa1, balance: "400000000")
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [owned],
            isNativeToken: true,
            contractAddress: "",
            amount: BigInt(1_000_000_000),
            gasBudget: Self.gasBudget,
            context: Self.context
        )
        XCTAssertEqual(plan.withdrawal, BigInt(600_000_000))

        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(
            base64TransactionData: try encode(plan, amount: BigInt(1_000_000_000)).base64EncodedString()
        ))
        XCTAssertEqual(summary.inputs, [
            .fundsWithdrawal(amount: 600_000_000, coinType: Self.nativeLong, source: .sender),
            .object(kind: .immOrOwnedObject, objectId: objectId(0xa1), mutable: nil),
            .pure(bytes: Data([0x00, 0xca, 0x9a, 0x3b, 0, 0, 0, 0])),
            .pure(bytes: try XCTUnwrap(Data(hexString: String(Self.recipient.dropFirst(2)))))
        ])
        XCTAssertEqual(summary.commands.count, 4)
        XCTAssertEqual(summary.commands[1], .mergeCoins(destination: .input(index: 1), sources: [.result(index: 0)]))
        XCTAssertEqual(summary.commands[2], .splitCoins(coin: .input(index: 1), amounts: [.input(index: 2)]))
        XCTAssertEqual(
            summary.commands[3],
            .transferObjects(objects: [.nestedResult(commandIndex: 2, resultIndex: 0)], address: .input(index: 3))
        )
        XCTAssertEqual(summary.gasPaymentCount, 0)
        let sui = Coin(asset: TokensStore.Token.suiSUI, address: Self.sender, hexPublicKey: "")
        let decodedTransfer = try XCTUnwrap(summary.singleTransfer(for: sui))
        XCTAssertEqual(decodedTransfer.recipient, Self.recipient)
        XCTAssertEqual(decodedTransfer.amount, 1_000_000_000)
    }

    func testTokenCoveredByOwnedCoinSplitsAmountAndPaysGasFromAddressBalance() throws {
        let owned = coinObject(type: Self.usdc, id: 0xb2, balance: "5000000")
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [owned],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(coinAddressBalance: .zero)
        )
        XCTAssertEqual(plan.withdrawal, .zero)
        XCTAssertNil(plan.gasCoin)

        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(
            base64TransactionData: try encode(plan, amount: BigInt(1_000_000)).base64EncodedString()
        ))
        XCTAssertEqual(summary.inputs.count, 3)
        XCTAssertEqual(summary.inputs[1], .pure(bytes: Data([0x40, 0x42, 0x0f, 0, 0, 0, 0, 0])))
        XCTAssertEqual(summary.commands, [
            .splitCoins(coin: .input(index: 0), amounts: [.input(index: 1)]),
            .transferObjects(objects: [.nestedResult(commandIndex: 0, resultIndex: 0)], address: .input(index: 2))
        ])
        XCTAssertEqual(summary.gasPaymentCount, 0)
    }

    func testTokenFromAddressBalancePaysGasWithCoveringSuiObject() throws {
        let gasCoin = coinObject(type: Self.nativeLong, id: 0xc3, balance: "4000000")
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [gasCoin],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(suiAddressBalance: .zero, coinAddressBalance: BigInt(1_000_000))
        )
        XCTAssertEqual(plan.gasCoin, gasCoin)

        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(
            base64TransactionData: try encode(plan, amount: BigInt(1_000_000)).base64EncodedString()
        ))
        XCTAssertEqual(summary.gasPaymentCount, 1)
    }

    // MARK: - Underfunded sends stay blocked

    func testNativeAddressBalanceMustCoverAmountPlusGas() throws {
        let amount = BigInt(1_000_000_000)
        XCTAssertNoThrow(try nativePlan(amount: amount, suiAddressBalance: amount + Self.gasBudget))
        XCTAssertThrowsError(try nativePlan(amount: amount, suiAddressBalance: amount + Self.gasBudget - 1)) {
            XCTAssertEqual($0 as? SuiSpendableCoinError, .nativeSelectionCannotCoverAmountAndGas)
        }
    }

    func testTokenAddressBalanceMustCoverShortfall() {
        XCTAssertThrowsError(try SuiAddressBalanceTransfer.plan(
            ownedCoins: [coinObject(type: Self.usdc, id: 0xd4, balance: "400000")],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(coinAddressBalance: BigInt(599_999))
        )) {
            XCTAssertEqual($0 as? SuiSpendableCoinError, .tokenSelectionCannotCoverAmount)
        }
    }

    func testTokenSendWithoutSuiForGasIsRejected() {
        XCTAssertThrowsError(try SuiAddressBalanceTransfer.plan(
            ownedCoins: [coinObject(type: Self.nativeLong, id: 0xe5, balance: "2999999")],
            isNativeToken: false,
            contractAddress: Self.usdc,
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: context(suiAddressBalance: Self.gasBudget - 1, coinAddressBalance: BigInt(1_000_000))
        )) {
            XCTAssertEqual($0 as? SuiSpendableCoinError, .tokenSelectionCannotCoverGas)
        }
    }

    // MARK: - Coin-object path stays untouched

    @MainActor
    func testCoveringCoinObjectsKeepTheWalletCorePayload() async throws {
        let coin = Coin(asset: TokensStore.Token.suiSUI, address: Self.sender, hexPublicKey: "")
        let owned = coinObject(type: Self.nativeLong, id: 0xf6, balance: "2000000000")

        let payload = try await KeysignPayloadFactory().buildTransfer(
            coin: coin,
            toAddress: Self.recipient,
            amount: BigInt(1_000_000_000),
            memo: nil,
            chainSpecific: .Sui(referenceGasPrice: 100, coins: [owned], gasBudget: Self.gasBudget),
            vault: Vault(name: "SuiAddressBalance")
        )

        XCTAssertNil(payload.signData)
    }

    // MARK: - Parser

    func testParserDecodesFundsWithdrawalAndValidDuring() throws {
        let summary = try XCTUnwrap(SuiTransactionDataParser.parse(base64TransactionData: Self.goldenSuiSend))
        XCTAssertEqual(summary.inputs.first, .fundsWithdrawal(amount: 1_000_000_000, coinType: Self.nativeLong, source: .sender))
        XCTAssertEqual(summary.commands.first, .moveCall(
            package: objectId(0x02),
            module: "coin",
            function: "redeem_funds",
            typeArguments: [Self.nativeLong],
            arguments: [.input(index: 0)]
        ))
        XCTAssertEqual(summary.gasBudget, 3_000_000)
        XCTAssertEqual(summary.gasPaymentCount, 0)
    }

    func testParserDecodesValidityAndRejectsMalformedInputs() throws {
        var bytes = try XCTUnwrap(Data(base64Encoded: Self.goldenSuiSend))
        let expirationTag = bytes.count - 58
        XCTAssertEqual(bytes[expirationTag], 2)
        bytes[expirationTag] = 3

        let withoutProposers = bytes + Data([0])
        XCTAssertNotNil(SuiTransactionDataParser.parse(base64TransactionData: withoutProposers.base64EncodedString()))

        // Some(AllowedProposers { epoch: 1332, proposers: [1, 2] })
        let withProposers = bytes + Data([1, 0x34, 0x05, 0, 0, 0, 0, 0, 0, 2, 1, 0, 0, 0, 2, 0, 0, 0])
        XCTAssertNotNil(SuiTransactionDataParser.parse(base64TransactionData: withProposers.base64EncodedString()))

        // Empty or unsorted AllowedProposers must be rejected
        let emptyProposers = bytes + Data([1, 0x34, 0x05, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertNil(SuiTransactionDataParser.parse(base64TransactionData: emptyProposers.base64EncodedString()))
        let unsortedProposers = bytes + Data([1, 0x34, 0x05, 0, 0, 0, 0, 0, 0, 2, 2, 0, 0, 0, 1, 0, 0, 0])
        XCTAssertNil(SuiTransactionDataParser.parse(base64TransactionData: unsortedProposers.base64EncodedString()))

        // WithdrawFrom::SenderAllowance (tag 2 + funder(32) + allowance(32))
        var allowanceBytes = try XCTUnwrap(Data(base64Encoded: Self.goldenSuiSend))
        // WithdrawFrom tag sits right before input[1] (Pure(0x20, recipient))
        let withdrawFromIndex = 56
        XCTAssertEqual(allowanceBytes[withdrawFromIndex], 0)
        let funder = Data(repeating: 0xaa, count: 32)
        let allowance = Data(repeating: 0xbb, count: 32)
        allowanceBytes.replaceSubrange(withdrawFromIndex...withdrawFromIndex, with: Data([2]) + funder + allowance)
        let allowanceSummary = try XCTUnwrap(SuiTransactionDataParser.parse(base64TransactionData: allowanceBytes.base64EncodedString()))
        XCTAssertEqual(
            allowanceSummary.inputs.first,
            .fundsWithdrawal(
                amount: 1_000_000_000,
                coinType: Self.nativeLong,
                source: .senderAllowance(
                    funder: "0x" + String(repeating: "aa", count: 32),
                    allowance: "0x" + String(repeating: "bb", count: 32)
                )
            )
        )
    }

    func testParserRejectsTruncatedTrailingOrNonCanonicalUleb() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: Self.goldenSuiSend))
        XCTAssertNil(SuiTransactionDataParser.parse(base64TransactionData: bytes.dropLast().base64EncodedString()))
        XCTAssertNil(SuiTransactionDataParser.parse(base64TransactionData: (bytes + Data([0])).base64EncodedString()))
        // Overlong ULEB128 for TransactionData::V1 (0x80 0x00 instead of 0x00)
        let nonCanonical = Data([0x80, 0x00]) + bytes.dropFirst()
        XCTAssertNil(SuiTransactionDataParser.parse(base64TransactionData: nonCanonical.base64EncodedString()))
    }

    func testPlannerGuardsBoundsEmptyContractAndNativeGasCoinFallback() throws {
        // Non-native token with empty contractAddress rejected
        XCTAssertThrowsError(try SuiAddressBalanceTransfer.plan(
            ownedCoins: [],
            isNativeToken: false,
            contractAddress: "   ",
            amount: BigInt(1_000_000),
            gasBudget: Self.gasBudget,
            context: Self.context
        ))
        // Native send pays gas from covering SUI object when address balance alone is < gasBudget
        // (owned [2M, 3M], amount 4M, gasBudget 3M, addressBalance 2M -> reserve 3M gasCoin, spend 2M + withdraw 2M)
        let smallCoin = coinObject(type: Self.nativeLong, id: 0xc3, balance: "2000000")
        let gasCoin = coinObject(type: Self.nativeLong, id: 0xc4, balance: "3000000")
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: [coinObject(type: Self.nativeLong, id: 0xc5, balance: "0"), smallCoin, gasCoin],
            isNativeToken: true,
            contractAddress: "",
            amount: BigInt(4_000_000),
            gasBudget: Self.gasBudget,
            context: context(suiAddressBalance: BigInt(2_000_000))
        )
        XCTAssertEqual(plan.gasCoin, gasCoin)
        XCTAssertEqual(plan.ownedCoins, [smallCoin])
        XCTAssertEqual(plan.withdrawal, BigInt(2_000_000))
    }

    // MARK: - GraphQL context

    /// Captured from graphql.mainnet.sui.io on 2026-12-05 for the golden sender.
    func testSendContextDecodesLiveResponse() throws {
        let json = #"""
        {"chainIdentifier":"4btiuiMPvEENsttpZC7CZ53DruC3MAgfznDbASZ7DR6S","epoch":{"epochId":1332},
         "address":{"gas":{"addressBalance":"5132053728"},"coin":{"addressBalance":"500000000"}}}
        """#
        let data = try JSONDecoder().decode(SuiAddressBalanceSendContextData.self, from: Data(json.utf8))
        XCTAssertEqual(try data.context(), context(coinAddressBalance: BigInt(500_000_000)))
    }

    func testSendContextTreatsNeverHeldCoinAsZeroButMissingBalanceAsError() throws {
        let neverHeld = #"{"chainIdentifier":"x","epoch":{"epochId":1},"address":{"gas":null,"coin":null}}"#
        let decoded = try JSONDecoder().decode(SuiAddressBalanceSendContextData.self, from: Data(neverHeld.utf8))
        XCTAssertEqual(try decoded.context().suiAddressBalance, .zero)

        let partial = #"{"chainIdentifier":"x","epoch":{"epochId":1},"address":{"gas":{},"coin":null}}"#
        let incomplete = try JSONDecoder().decode(SuiAddressBalanceSendContextData.self, from: Data(partial.utf8))
        XCTAssertThrowsError(try incomplete.context())
    }

    func testJoinReviewDerivesRecipientAndAmountFromSignedSuiBytes() throws {
        let sui = Coin(asset: TokensStore.Token.suiSUI, address: Self.sender, hexPublicKey: "")
        let payload = KeysignPayload(
            coin: sui,
            toAddress: objectId(0xff),
            toAmount: BigInt(9_000_000_000),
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
            signData: .signSui(SignSui(unsignedTxMsg: Self.goldenSuiSend))
        )
        let transfer = try XCTUnwrap(JoinKeysignReviewPresentation.signedTransfer(of: payload))
        XCTAssertEqual(transfer.recipient, Self.recipient)
        XCTAssertEqual(transfer.amount, Decimal(1))

        // Mismatched coin type (USDC PTB presented under SUI coin) must return nil
        let mismatched = payload.withSignData(.signSui(SignSui(unsignedTxMsg: Self.goldenUsdcSend)))
        XCTAssertNil(JoinKeysignReviewPresentation.signedTransfer(of: mismatched))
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

    private func nativePlan(amount: BigInt, suiAddressBalance: BigInt) throws -> SuiAddressBalancePlan {
        try SuiAddressBalanceTransfer.plan(
            ownedCoins: [],
            isNativeToken: true,
            contractAddress: "",
            amount: amount,
            gasBudget: Self.gasBudget,
            context: context(suiAddressBalance: suiAddressBalance)
        )
    }

    private func context(
        suiAddressBalance: BigInt = BigInt(5_132_053_728),
        coinAddressBalance: BigInt = BigInt(5_132_053_728)
    ) -> SuiAddressBalanceContext {
        SuiAddressBalanceContext(
            chainIdentifier: Self.context.chainIdentifier,
            epoch: Self.context.epoch,
            suiAddressBalance: suiAddressBalance,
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
