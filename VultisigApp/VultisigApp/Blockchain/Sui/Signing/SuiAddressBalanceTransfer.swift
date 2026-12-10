//
//  SuiAddressBalanceTransfer.swift
//  VultisigApp
//

import Foundation
import BigInt
import WalletCore

/// Chain state needed to spend from a Sui address balance (SIP-58).
struct SuiAddressBalanceContext: Equatable {
    /// Base58 genesis checkpoint digest, bound into `ValidDuring.chain`.
    let chainIdentifier: String
    let epoch: UInt64
    /// SUI held in the sender's address balance, in MIST.
    let suiAddressBalance: BigInt
    /// Address balance of the coin being sent; equals `suiAddressBalance` for native SUI.
    let coinAddressBalance: BigInt
}

/// Which funds an address-balance send spends.
struct SuiAddressBalancePlan: Equatable {
    let coinType: String
    /// Owned `Coin<T>` objects of the sent type, spent before the address balance.
    let ownedCoins: [[String: String]]
    /// Amount redeemed from the address balance into a `Coin<T>`.
    let withdrawal: BigInt
    /// SUI object paying gas; `nil` pays gas from the SUI address balance.
    let gasCoin: [String: String]?

    var ownedTotal: BigInt {
        SuiAddressBalanceTransfer.total(ownedCoins)
    }
}

/// Builds Sui sends that spend address balances (SIP-58), for wallets whose
/// owned `Coin<T>` objects alone cannot cover the send or its gas.
///
/// The result is raw `TransactionData` BCS, carried as `signSui` and signed
/// verbatim by every device.
enum SuiAddressBalanceTransfer {

    /// Owned objects first, the address balance for the shortfall. Throws the
    /// same `SuiSpendableCoinError` as the coin-object gate when even the
    /// combined funds cannot cover the send.
    static func plan(
        ownedCoins: [[String: String]],
        isNativeToken: Bool,
        contractAddress: String,
        amount: BigInt,
        gasBudget: BigInt,
        context: SuiAddressBalanceContext
    ) throws -> SuiAddressBalancePlan {
        guard amount > .zero, gasBudget > .zero else {
            throw isNativeToken
                ? SuiSpendableCoinError.nativeSelectionCannotCoverAmountAndGas
                : SuiSpendableCoinError.tokenSelectionCannotCoverAmount
        }
        guard isNativeToken || !contractAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SuiSpendableCoinError.tokenSelectionCannotCoverAmount
        }
        let nonZeroCoins = ownedCoins.filter { SuiCoinType.balance(of: $0) > .zero }
        let coinType = SuiCoinType.expectedType(isNativeToken: isNativeToken, contractAddress: contractAddress)

        if isNativeToken {
            let nativeObjects = nonZeroCoins.filter { SuiCoinType.isNative($0["coinType"] ?? .empty) }
            let selected = SuiCoinType.selectInputCoins(nativeObjects, covering: amount)
            let withdrawal = shortfall(of: amount, after: selected)
            if context.suiAddressBalance >= withdrawal + gasBudget {
                return SuiAddressBalancePlan(coinType: coinType, ownedCoins: selected, withdrawal: withdrawal, gasCoin: nil)
            }
            if let gasCoin = SuiCoinType.selectGasObject(nativeObjects, gasBudget: gasBudget) {
                let gasId = gasCoin["objectID"] ?? .empty
                let gasCoinBalance = SuiCoinType.balance(of: gasCoin)
                let neededFromOthers = max(BigInt.zero, amount + gasBudget - gasCoinBalance)
                let remaining = nativeObjects.filter { ($0["objectID"] ?? .empty) != gasId }
                let spendSelected = neededFromOthers > .zero
                    ? SuiCoinType.selectInputCoins(
                        remaining,
                        covering: neededFromOthers,
                        maxObjects: SuiConstants.maxInputCoinObjects - 1
                    )
                    : []
                let spendWithdrawal = shortfall(of: neededFromOthers, after: spendSelected)
                if context.suiAddressBalance >= spendWithdrawal {
                    return SuiAddressBalancePlan(coinType: coinType, ownedCoins: spendSelected, withdrawal: spendWithdrawal, gasCoin: gasCoin)
                }
            }
            throw SuiSpendableCoinError.nativeSelectionCannotCoverAmountAndGas
        }

        let tokenObjects = nonZeroCoins.filter {
            let type = $0["coinType"] ?? .empty
            return SuiCoinType.matches(type, coinType) && !SuiCoinType.isNative(type)
        }
        let selected = SuiCoinType.selectInputCoins(tokenObjects, covering: amount)
        let withdrawal = shortfall(of: amount, after: selected)
        guard context.coinAddressBalance >= withdrawal else {
            throw SuiSpendableCoinError.tokenSelectionCannotCoverAmount
        }
        let gasCoin = SuiCoinType.selectGasObject(nonZeroCoins, gasBudget: gasBudget)
        guard gasCoin != nil || context.suiAddressBalance >= gasBudget else {
            throw SuiSpendableCoinError.tokenSelectionCannotCoverGas
        }
        return SuiAddressBalancePlan(coinType: coinType, ownedCoins: selected, withdrawal: withdrawal, gasCoin: gasCoin)
    }

    /// The plan as raw `TransactionData` BCS, built by WalletCore's SIP-58
    /// `SuiSigningInput`: `PaySui` for native SUI, `Pay` for a token. Gas comes
    /// from `plan.gasCoin`, or from the SUI address balance under a
    /// `ValidDuring` window over the current and next epoch.
    static func transactionData(
        plan: SuiAddressBalancePlan,
        sender: String,
        recipient: String,
        amount: BigInt,
        referenceGasPrice: BigInt,
        gasBudget: BigInt,
        context: SuiAddressBalanceContext,
        nonce: UInt32
    ) throws -> Data {
        guard amount > .zero, referenceGasPrice > .zero, gasBudget > .zero else {
            throw HelperError.runtimeError("Sui address-balance transfer amount and gas must be positive")
        }
        let isNative = SuiCoinType.isNative(plan.coinType)
        let gasCoinSurplus: BigInt
        if isNative, let gasCoin = plan.gasCoin {
            let gasCoinBalance = SuiCoinType.balance(of: gasCoin)
            guard gasCoinBalance >= gasBudget else {
                throw HelperError.runtimeError("Sui address-balance transfer gas coin does not cover gas budget")
            }
            gasCoinSurplus = gasCoinBalance - gasBudget
        } else {
            gasCoinSurplus = .zero
        }
        guard plan.withdrawal >= .zero, plan.ownedTotal + gasCoinSurplus + plan.withdrawal >= amount else {
            throw HelperError.runtimeError("Sui address-balance transfer funding does not cover amount")
        }
        guard let recipientAddress = AnyAddress(string: recipient, coin: .sui) else {
            throw HelperError.runtimeError("fail to get to address")
        }
        let withdrawal = try u64(plan.withdrawal)
        let amounts = [try u64(amount)]
        let budget = try u64(gasBudget)
        let gasPrice = try u64(referenceGasPrice)
        let ownedCoins = try plan.ownedCoins.map(SuiHelper.objectRef(from:))
        let gasCoin = try plan.gasCoin.map(SuiHelper.objectRef(from:))

        var input = SuiSigningInput.with {
            $0.signer = sender
            $0.gasBudget = budget
            $0.referenceGasPrice = gasPrice
        }
        if gasCoin == nil {
            input.validDuring = try validDuring(context: context, nonce: nonce)
        }
        if SuiCoinType.isNative(plan.coinType) {
            input.paySui = SuiPaySui.with {
                $0.inputCoins = (gasCoin.map { [$0] } ?? []) + ownedCoins
                $0.recipients = [recipientAddress.description]
                $0.amounts = amounts
                $0.addressBalanceAmount = withdrawal
            }
        } else {
            input.pay = SuiPay.with {
                $0.inputCoins = ownedCoins
                $0.recipients = [recipientAddress.description]
                $0.amounts = amounts
                if withdrawal > 0 {
                    $0.coinType = plan.coinType
                    $0.addressBalanceAmount = withdrawal
                }
                if let gasCoin {
                    $0.gas = gasCoin
                }
            }
        }

        let hashes = TransactionCompiler.preImageHashes(coinType: .sui, txInputData: try input.serializedData())
        let output = try TxCompilerPreSigningOutput(serializedBytes: hashes)
        guard output.errorMessage.isEmpty else {
            throw HelperError.runtimeError(output.errorMessage)
        }
        guard output.data.count > intentPrefixLength else {
            throw HelperError.runtimeError("WalletCore returned no Sui TransactionData")
        }
        return Data(output.data.dropFirst(intentPrefixLength))
    }

    /// WalletCore prefixes the transaction intent; `signSui` carries bare `TransactionData`.
    private static let intentPrefixLength = 3

    private static func validDuring(context: SuiAddressBalanceContext, nonce: UInt32) throws -> SuiValidDuring {
        let (maxEpoch, overflow) = context.epoch.addingReportingOverflow(1)
        guard !overflow else {
            throw HelperError.runtimeError("Sui epoch is out of range")
        }
        return SuiValidDuring.with {
            $0.minEpoch = context.epoch
            $0.maxEpoch = maxEpoch
            $0.chain = context.chainIdentifier
            $0.nonce = nonce
        }
    }

    private static func u64(_ value: BigInt) throws -> UInt64 {
        guard let narrowed = UInt64(exactly: value) else {
            throw HelperError.runtimeError("Sui amount out of u64 range: \(value)")
        }
        return narrowed
    }

    static func total(_ coins: [[String: String]]) -> BigInt {
        coins.reduce(BigInt.zero) { $0 + SuiCoinType.balance(of: $1) }
    }

    private static func shortfall(of amount: BigInt, after coins: [[String: String]]) -> BigInt {
        max(.zero, amount - total(coins))
    }
}
