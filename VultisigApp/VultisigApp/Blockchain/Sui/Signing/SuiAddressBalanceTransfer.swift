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
                let remaining = nativeObjects.filter { ($0["objectID"] ?? .empty) != gasId }
                let spendSelected = SuiCoinType.selectInputCoins(remaining, covering: amount)
                let spendWithdrawal = shortfall(of: amount, after: spendSelected)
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

    /// Serializes the plan as `TransactionData::V1`: redeem the withdrawal via
    /// `0x2::coin::redeem_funds<T>`, merge it with the owned coins, split off
    /// `amount` when they hold more, and transfer the coin to `recipient`.
    /// Always `ValidDuring` the current and next epoch.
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
        _ = try u64(amount)
        guard plan.withdrawal >= .zero, plan.ownedTotal + plan.withdrawal >= amount else {
            throw HelperError.runtimeError("Sui address-balance transfer funding does not cover amount")
        }
        guard AnyAddress.isValid(string: recipient, coin: .sui) else {
            throw HelperError.runtimeError("fail to get to address")
        }
        let senderAddress = try address(sender)
        let (inputs, commands) = try programmableTransaction(plan: plan, recipient: try address(recipient), amount: amount)

        var writer = SuiBCSWriter()
        writer.uleb128(0) // TransactionData::V1
        writer.uleb128(0) // TransactionKind::ProgrammableTransaction
        writer.sequence(inputs)
        writer.sequence(commands)
        writer.raw(senderAddress)
        // GasData { payment, owner, price, budget }
        writer.sequence(try plan.gasCoin.map { [try objectRef($0)] } ?? [])
        writer.raw(senderAddress)
        writer.u64(try u64(referenceGasPrice))
        writer.u64(try u64(gasBudget))
        writer.raw(try validDuring(context: context, nonce: nonce))
        return writer.data
    }

    /// The PTB inputs and commands: redeem, merge, split (whenever owned objects
    /// participate so the signed bytes state the exact transfer amount), transfer.
    private static func programmableTransaction(
        plan: SuiAddressBalancePlan,
        recipient: Data,
        amount: BigInt
    ) throws -> (inputs: [Data], commands: [Data]) {
        var inputs: [Data] = []
        var commands: [Data] = []
        var redeemed: [Argument] = []
        var owned: [Argument] = []

        if plan.withdrawal > .zero {
            let tag = try typeTag(plan.coinType)
            inputs.append(fundsWithdrawal(amount: try u64(plan.withdrawal), typeTag: tag))
            commands.append(redeemFunds(typeTag: tag, withdrawal: .input(0)))
            redeemed.append(.result(0))
        }
        for coin in plan.ownedCoins {
            owned.append(.input(UInt16(inputs.count)))
            inputs.append(immOrOwnedObject(try objectRef(coin)))
        }
        let coins = owned + redeemed
        guard let destination = coins.first else {
            throw HelperError.runtimeError("Sui address-balance send has no funds to transfer")
        }
        if coins.count > 1 {
            commands.append(mergeCoins(destination: destination, sources: Array(coins.dropFirst())))
        }

        var transferred = destination
        if !plan.ownedCoins.isEmpty {
            inputs.append(pure(u64Bytes(try u64(amount))))
            commands.append(splitCoins(coin: destination, amount: .input(UInt16(inputs.count - 1))))
            transferred = .nestedResult(UInt16(commands.count - 1), 0)
        }
        inputs.append(pure(recipient))
        commands.append(transferObjects(transferred, to: .input(UInt16(inputs.count - 1))))
        return (inputs, commands)
    }

    // MARK: - CallArg / Command encoding

    private enum Argument {
        case input(UInt16)
        case result(UInt16)
        case nestedResult(UInt16, UInt16)

        var bcs: Data {
            var writer = SuiBCSWriter()
            switch self {
            case .input(let index):
                writer.uleb128(1)
                writer.u16(index)
            case .result(let index):
                writer.uleb128(2)
                writer.u16(index)
            case .nestedResult(let command, let result):
                writer.uleb128(3)
                writer.u16(command)
                writer.u16(result)
            }
            return writer.data
        }
    }

    /// `CallArg::FundsWithdrawal { MaxAmountU64(amount), Balance(T), Sender }`.
    private static func fundsWithdrawal(amount: UInt64, typeTag: Data) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(2) // CallArg::FundsWithdrawal
        writer.uleb128(0) // Reservation::MaxAmountU64
        writer.u64(amount)
        writer.uleb128(0) // WithdrawalTypeArg::Balance
        writer.raw(typeTag)
        writer.uleb128(0) // WithdrawFrom::Sender
        return writer.data
    }

    private static func immOrOwnedObject(_ objectRef: Data) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(1) // CallArg::Object
        writer.uleb128(0) // ObjectArg::ImmOrOwnedObject
        writer.raw(objectRef)
        return writer.data
    }

    private static func pure(_ value: Data) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(0) // CallArg::Pure
        writer.bytes(value)
        return writer.data
    }

    private static func redeemFunds(typeTag: Data, withdrawal: Argument) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(0) // Command::MoveCall
        writer.raw(frameworkAddress)
        writer.string("coin")
        writer.string("redeem_funds")
        writer.sequence([typeTag])
        writer.sequence([withdrawal.bcs])
        return writer.data
    }

    private static func transferObjects(_ object: Argument, to recipient: Argument) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(1) // Command::TransferObjects
        writer.sequence([object.bcs])
        writer.raw(recipient.bcs)
        return writer.data
    }

    private static func splitCoins(coin: Argument, amount: Argument) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(2) // Command::SplitCoins
        writer.raw(coin.bcs)
        writer.sequence([amount.bcs])
        return writer.data
    }

    private static func mergeCoins(destination: Argument, sources: [Argument]) -> Data {
        var writer = SuiBCSWriter()
        writer.uleb128(3) // Command::MergeCoins
        writer.raw(destination.bcs)
        writer.sequence(sources.map(\.bcs))
        return writer.data
    }

    /// `TransactionExpiration::ValidDuring` for `[epoch, epoch + 1]`, no
    /// timestamps, bound to `chainIdentifier`.
    private static func validDuring(context: SuiAddressBalanceContext, nonce: UInt32) throws -> Data {
        let (maxEpoch, overflow) = context.epoch.addingReportingOverflow(1)
        guard !overflow else {
            throw HelperError.runtimeError("Sui epoch is out of range")
        }
        guard let chain = Base58.decodeNoCheck(string: context.chainIdentifier), chain.count == 32 else {
            throw HelperError.runtimeError("Sui chain identifier is not a 32-byte digest")
        }
        var writer = SuiBCSWriter()
        writer.uleb128(2) // TransactionExpiration::ValidDuring
        writer.uleb128(1) // min_epoch: Some
        writer.u64(context.epoch)
        writer.uleb128(1) // max_epoch: Some
        writer.u64(maxEpoch)
        writer.uleb128(0) // min_timestamp: None
        writer.uleb128(0) // max_timestamp: None
        writer.bytes(chain)
        writer.u32(nonce)
        return writer.data
    }

    // MARK: - Primitive encoding

    private static let frameworkAddress = Data(repeating: 0, count: 31) + Data([2])

    private static let maxTypeTagDepth = 8
    private static let primitiveTypeTags: [String: Int] = [
        "bool": 0, "u8": 1, "u64": 2, "u128": 3, "address": 4,
        "signer": 5, "u16": 8, "u32": 9, "u256": 10
    ]

    /// Encodes a Move `TypeTag` (primitive, `vector<T>`, or generic `address::module::Name<...>`).
    private static func typeTag(_ raw: String, depth: Int = 0) throws -> Data {
        guard depth < maxTypeTagDepth else {
            throw HelperError.runtimeError("Sui coin type nested too deeply: \(raw)")
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let primitive = primitiveTypeTags[text] {
            var writer = SuiBCSWriter()
            writer.uleb128(primitive)
            return writer.data
        }
        if text.hasPrefix("vector<"), text.hasSuffix(">") {
            let inner = String(text.dropFirst(7).dropLast())
            var writer = SuiBCSWriter()
            writer.uleb128(6) // TypeTag::Vector
            writer.raw(try typeTag(inner, depth: depth + 1))
            return writer.data
        }
        let head: String
        let params: [Data]
        if let open = text.firstIndex(of: "<") {
            guard text.hasSuffix(">") else {
                throw HelperError.runtimeError("Malformed Sui coin type: \(raw)")
            }
            head = String(text[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            let inner = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            params = try splitTopLevelTypeArgs(inner).map { try typeTag($0, depth: depth + 1) }
        } else {
            guard !text.contains(">") else {
                throw HelperError.runtimeError("Malformed Sui coin type: \(raw)")
            }
            head = text
            params = []
        }
        let parts = head.components(separatedBy: "::")
        guard parts.count == 3, !parts[1].isEmpty, !parts[2].isEmpty else {
            throw HelperError.runtimeError("Unsupported Sui coin type for an address-balance send: \(raw)")
        }
        var writer = SuiBCSWriter()
        writer.uleb128(7) // TypeTag::Struct
        writer.raw(try address(parts[0]))
        writer.string(parts[1])
        writer.string(parts[2])
        writer.sequence(params)
        return writer.data
    }

    private static func splitTopLevelTypeArgs(_ inner: String) throws -> [String] {
        var result: [String] = []
        var current = ""
        var angleDepth = 0
        for ch in inner {
            switch ch {
            case "<":
                angleDepth += 1
                current.append(ch)
            case ">":
                angleDepth -= 1
                guard angleDepth >= 0 else {
                    throw HelperError.runtimeError("Unbalanced generic arguments in Sui type")
                }
                current.append(ch)
            case "," where angleDepth == 0:
                let item = current.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !item.isEmpty else {
                    throw HelperError.runtimeError("Empty generic argument in Sui type")
                }
                result.append(item)
                current = ""
            default:
                current.append(ch)
            }
        }
        guard angleDepth == 0 else {
            throw HelperError.runtimeError("Unbalanced generic arguments in Sui type")
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !last.isEmpty else {
            throw HelperError.runtimeError("Empty generic argument in Sui type")
        }
        result.append(last)
        return result
    }

    /// `ObjectRef = (ObjectID, SequenceNumber, ObjectDigest)`.
    private static func objectRef(_ coin: [String: String]) throws -> Data {
        guard let objectID = coin["objectID"],
              let version = coin["version"].flatMap(UInt64.init),
              let digest = coin["objectDigest"].flatMap({ Base58.decodeNoCheck(string: $0) }),
              digest.count == 32 else {
            throw HelperError.runtimeError(
                "Malformed SUI coin object: objectID, version, and objectDigest are required"
            )
        }
        var writer = SuiBCSWriter()
        writer.raw(try address(objectID))
        writer.u64(version)
        writer.bytes(digest)
        return writer.data
    }

    /// 32-byte Sui address from `0x`-prefixed hex, left-padding short forms.
    private static func address(_ hex: String) throws -> Data {
        let digits = hex.lowercased().hasPrefix("0x") ? String(hex.dropFirst(2)) : ""
        guard !digits.isEmpty, digits.count <= 64,
              let bytes = Data(hexString: String(repeating: "0", count: 64 - digits.count) + digits),
              bytes.count == 32 else {
            throw HelperError.runtimeError("Invalid Sui address: \(hex)")
        }
        return bytes
    }

    private static func u64(_ value: BigInt) throws -> UInt64 {
        guard let narrowed = UInt64(exactly: value) else {
            throw HelperError.runtimeError("Sui amount out of u64 range: \(value)")
        }
        return narrowed
    }

    private static func u64Bytes(_ value: UInt64) -> Data {
        var writer = SuiBCSWriter()
        writer.u64(value)
        return writer.data
    }

    static func total(_ coins: [[String: String]]) -> BigInt {
        coins.reduce(BigInt.zero) { $0 + SuiCoinType.balance(of: $1) }
    }

    private static func shortfall(of amount: BigInt, after coins: [[String: String]]) -> BigInt {
        max(.zero, amount - total(coins))
    }
}

/// Minimal little-endian BCS writer; the inverse of `BCSReader`.
struct SuiBCSWriter {
    private(set) var data = Data()

    mutating func raw(_ bytes: Data) {
        data.append(bytes)
    }

    mutating func uleb128(_ value: Int) {
        var remaining = UInt64(value)
        repeat {
            var byte = UInt8(remaining & 0x7f)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            data.append(byte)
        } while remaining != 0
    }

    mutating func u16(_ value: UInt16) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func u32(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func u64(_ value: UInt64) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// ULEB128 length prefix, then the bytes.
    mutating func bytes(_ value: Data) {
        uleb128(value.count)
        data.append(value)
    }

    mutating func string(_ value: String) {
        bytes(Data(value.utf8))
    }

    /// ULEB128 element count, then each already-encoded element.
    mutating func sequence(_ elements: [Data]) {
        uleb128(elements.count)
        elements.forEach { data.append($0) }
    }
}
