//
//  SuiTransactionDataParser.swift
//  VultisigApp
//

import Foundation

/// A best-effort decode of a Sui `TransactionData` (V1) BCS payload, used only
/// to render a human-readable summary on the keysign verify screen. The bytes
/// themselves are always signed verbatim — this parser never feeds the signing
/// pipeline, so a decode failure degrades gracefully to showing the raw base64.
struct SuiTransactionDataSummary: Equatable {
    let sender: String
    let gasOwner: String
    let gasBudget: UInt64
    let gasPrice: UInt64
    let gasPaymentCount: Int
    let inputs: [SuiPtbInput]
    let commands: [SuiCommand]

    var inputCount: Int { inputs.count }
    var commandCount: Int { commands.count }

    /// Recipient and raw amount when the BCS bytes prove the full transfer graph
    /// and asset type: a bare `redeem_funds<T> + TransferObjects` from the
    /// sender's address balance, or `SplitCoins(target, [Pure u64])` immediately
    /// before `TransferObjects([NestedResult(split, 0)], Pure addr)` where every
    /// prior command feeds `target` and either a `FundsWithdrawal(sender)` proves
    /// `T` matches `coin` or `target == .gasCoin` with `coin.isNativeToken`.
    func singleTransfer(for coin: Coin) -> (recipient: String, amount: UInt64)? {
        guard case let .transferObjects(objects, addressArg)? = commands.last,
              objects.count == 1,
              let recipient = pureAddress(at: addressArg) else {
            return nil
        }

        let withdrawals: [(index: Int, amount: UInt64, coinType: String, source: SuiPtbInput.FundsWithdrawalSource)] =
            inputs.enumerated().compactMap { idx, input in
                guard case let .fundsWithdrawal(amount, coinType, source) = input else { return nil }
                return (idx, amount, coinType, source)
            }
        guard withdrawals.count <= 1, withdrawals.allSatisfy({ $0.source == .sender }) else {
            return nil
        }
        let expectedType = SuiCoinType.expectedType(
            isNativeToken: coin.isNativeToken,
            contractAddress: coin.contractAddress
        )

        switch objects[0] {
        case .result(let index):
            guard commands.count == 2,
                  index == 0,
                  let withdrawal = withdrawals.first,
                  SuiCoinType.matches(withdrawal.coinType, expectedType),
                  isMatchingRedeemFunds(commands[0], withdrawalIndex: withdrawal.index, coinType: withdrawal.coinType)
            else { return nil }
            return (recipient, withdrawal.amount)

        case .nestedResult(let commandIndex, let resultIndex):
            let splitIndex = commands.count - 2
            guard resultIndex == 0,
                  commandIndex == splitIndex,
                  splitIndex >= 0,
                  case let .splitCoins(targetCoin, amounts) = commands[splitIndex],
                  amounts.count == 1,
                  let splitAmount = pureU64(at: amounts[0]) else {
                return nil
            }
            let prefix = commands.prefix(splitIndex)
            if let withdrawal = withdrawals.first {
                // `[redeem, MergeCoins(target, [Result(0), Input...])]`, or WalletCore's
                // `[MergeCoins(target, [Input...]), redeem, MergeCoins(target, [Result(1)])]`.
                let redeemIndex: Int
                switch prefix.count {
                case 2:
                    redeemIndex = 0
                case 3:
                    guard case let .mergeCoins(dest, sources) = prefix[0],
                          dest == targetCoin,
                          !sources.isEmpty,
                          sources.allSatisfy(Self.isInput) else { return nil }
                    redeemIndex = 1
                default:
                    return nil
                }
                let redeemed = SuiArgument.result(index: redeemIndex)
                guard SuiCoinType.matches(withdrawal.coinType, expectedType),
                      isMatchingRedeemFunds(prefix[redeemIndex], withdrawalIndex: withdrawal.index, coinType: withdrawal.coinType),
                      case let .mergeCoins(dest, sources) = prefix[redeemIndex + 1],
                      dest == targetCoin,
                      sources.contains(redeemed),
                      sources.allSatisfy({ $0 == redeemed || Self.isInput($0) }) else { return nil }
                return (recipient, splitAmount)
            }
            guard prefix.count <= 1 else { return nil }
            if let merge = prefix.first {
                guard case let .mergeCoins(dest, sources) = merge,
                      dest == targetCoin,
                      sources.allSatisfy(Self.isInput) else {
                    return nil
                }
            }
            guard targetCoin == .gasCoin, coin.isNativeToken else { return nil }
            return (recipient, splitAmount)

        default:
            return nil
        }
    }

    private static func isInput(_ argument: SuiArgument) -> Bool {
        if case .input = argument { return true }
        return false
    }

    private func isMatchingRedeemFunds(_ command: SuiCommand, withdrawalIndex: Int, coinType: String) -> Bool {
        guard case let .moveCall(package, module, function, typeArguments, arguments) = command else {
            return false
        }
        return SuiCoinType.normalize(package) == "0x2"
            && module == "coin"
            && function == "redeem_funds"
            && typeArguments.count == 1
            && SuiCoinType.matches(typeArguments[0], coinType)
            && arguments == [.input(index: withdrawalIndex)]
    }

    private func pureAddress(at argument: SuiArgument) -> String? {
        guard case let .input(index) = argument,
              index < inputs.count,
              case let .pure(bytes) = inputs[index],
              bytes.count == 32 else { return nil }
        return "0x" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func pureU64(at argument: SuiArgument) -> UInt64? {
        guard case let .input(index) = argument,
              index < inputs.count,
              case let .pure(bytes) = inputs[index],
              bytes.count == 8 else { return nil }
        var value: UInt64 = 0
        for (i, byte) in bytes.enumerated() {
            value |= UInt64(byte) << (8 * i)
        }
        return value
    }
}

/// A PTB argument reference, mirroring the Windows `SuiArgument` union.
enum SuiArgument: Equatable {
    case gasCoin
    case input(index: Int)
    case result(index: Int)
    case nestedResult(commandIndex: Int, resultIndex: Int)
}

/// A decoded PTB input, mirroring the Windows `SuiPtbInput` union. `pure`
/// carries the raw BCS bytes (we don't have the consuming call's ABI offline,
/// so values are rendered best-effort); object inputs carry their id + kind.
enum SuiPtbInput: Equatable {
    enum ObjectKind: String, Equatable {
        case immOrOwnedObject = "ImmOrOwnedObject"
        case sharedObject = "SharedObject"
        case receiving = "Receiving"
    }

    enum FundsWithdrawalSource: Equatable {
        case sender
        case sponsor
        case senderAllowance(funder: String, allowance: String)
    }

    case pure(bytes: Data)
    case object(kind: ObjectKind, objectId: String, mutable: Bool?)
    /// SIP-58 withdrawal of up to `amount` of `coinType` from an address balance.
    case fundsWithdrawal(amount: UInt64, coinType: String, source: FundsWithdrawalSource)
}

/// A decoded PTB command, mirroring the Windows `SuiCommand` union.
enum SuiCommand: Equatable {
    case moveCall(package: String, module: String, function: String, typeArguments: [String], arguments: [SuiArgument])
    case transferObjects(objects: [SuiArgument], address: SuiArgument)
    case splitCoins(coin: SuiArgument, amounts: [SuiArgument])
    case mergeCoins(destination: SuiArgument, sources: [SuiArgument])
    case publish(moduleCount: Int, dependencyCount: Int)
    case makeMoveVec(type: String?, elements: [SuiArgument])
    case upgrade(moduleCount: Int, dependencyCount: Int, package: String, ticket: SuiArgument)
}

enum SuiTransactionDataParser {

    /// Decodes the subset of `TransactionData::V1` we surface to the user.
    /// Returns `nil` for any unexpected shape so callers fall back to raw bytes.
    static func parse(base64TransactionData: String) -> SuiTransactionDataSummary? {
        guard let data = Data(base64Encoded: base64TransactionData),
              data.base64EncodedString() == base64TransactionData else { return nil }
        var reader = BCSReader(data: data)

        // TransactionData is an enum; V1 is variant 0.
        guard let kind = reader.readULEB128(), kind == 0 else { return nil }

        // TransactionDataV1 { kind: TransactionKind, sender, gas_data, expiration }
        // TransactionKind is an enum; ProgrammableTransaction is variant 0.
        guard let txKind = reader.readULEB128(), txKind == 0 else { return nil }

        // ProgrammableTransaction { inputs: Vec<CallArg>, commands: Vec<Command> }
        guard let inputs = readInputs(&reader),
              let commands = readCommands(&reader) else {
            return nil
        }

        // sender: address (32 bytes)
        guard let sender = reader.readAddressHex() else { return nil }

        // GasData { payment: Vec<ObjectRef>, owner: address, price: u64, budget: u64 }
        guard let paymentCount = reader.readCount() else { return nil }
        for _ in 0..<paymentCount {
            // ObjectRef = (ObjectID(32), SequenceNumber(u64), ObjectDigest(non-empty vec<u8>))
            guard reader.skip(32 + 8), let digestLen = reader.readCount(), digestLen > 0, reader.skip(digestLen) else {
                return nil
            }
        }
        guard let gasOwner = reader.readAddressHex(),
              let gasPrice = reader.readU64(),
              let gasBudget = reader.readU64(),
              skipExpiration(&reader),
              reader.remaining == 0 else { return nil }

        return SuiTransactionDataSummary(
            sender: sender,
            gasOwner: gasOwner,
            gasBudget: gasBudget,
            gasPrice: gasPrice,
            gasPaymentCount: paymentCount,
            inputs: inputs,
            commands: commands
        )
    }

    // MARK: - Inputs

    private static func readInputs(_ reader: inout BCSReader) -> [SuiPtbInput]? {
        guard let count = reader.readCount() else { return nil }
        var inputs: [SuiPtbInput] = []
        inputs.reserveCapacity(count)
        for _ in 0..<count {
            guard let input = readInput(&reader) else { return nil }
            inputs.append(input)
        }
        return inputs
    }

    /// CallArg = enum { Pure(Vec<u8>)(0), Object(ObjectArg)(1),
    /// FundsWithdrawal(FundsWithdrawalArg)(2) }.
    private static func readInput(_ reader: inout BCSReader) -> SuiPtbInput? {
        guard let variant = reader.readULEB128() else { return nil }
        switch variant {
        case 0:
            guard let bytes = reader.readBytesVec() else { return nil }
            return .pure(bytes: bytes)
        case 1:
            return readObjectArg(&reader)
        case 2:
            return readFundsWithdrawal(&reader)
        default:
            return nil
        }
    }

    /// FundsWithdrawalArg { reservation: Reservation, type_arg: WithdrawalTypeArg,
    /// withdraw_from: WithdrawFrom }, where Reservation = { MaxAmountU64(u64)(0) },
    /// WithdrawalTypeArg = { Balance(TypeTag)(0) } and WithdrawFrom =
    /// { Sender(0), Sponsor(1), SenderAllowance { funder, allowance }(2) }.
    private static func readFundsWithdrawal(_ reader: inout BCSReader) -> SuiPtbInput? {
        guard reader.readULEB128() == 0,
              let amount = reader.readU64(),
              reader.readULEB128() == 0,
              let coinType = readTypeTag(&reader),
              let sourceTag = reader.readULEB128() else { return nil }
        let source: SuiPtbInput.FundsWithdrawalSource
        switch sourceTag {
        case 0:
            source = .sender
        case 1:
            source = .sponsor
        case 2:
            guard let funder = reader.readAddressHex(),
                  let allowance = reader.readAddressHex() else { return nil }
            source = .senderAllowance(funder: funder, allowance: allowance)
        default:
            return nil
        }
        return .fundsWithdrawal(amount: amount, coinType: coinType, source: source)
    }

    // MARK: - Expiration

    /// TransactionExpiration = enum { None(0), Epoch(u64)(1),
    /// ValidDuring { min_epoch, max_epoch, min_timestamp, max_timestamp:
    /// Option<u64>, chain: Digest, nonce: u32 }(2), Validity { ..ValidDuring,
    /// allowed_proposers: Option<{ epoch: u64, proposers: Vec<u32> }> }(3) }.
    private static func skipExpiration(_ reader: inout BCSReader) -> Bool {
        guard let variant = reader.readULEB128() else { return false }
        switch variant {
        case 0:
            return true
        case 1:
            return reader.skip(8)
        case 2:
            return skipValidDuring(&reader)
        case 3:
            return skipValidDuring(&reader) && skipAllowedProposers(&reader)
        default:
            return false
        }
    }

    /// Option<AllowedProposers { epoch: u64, proposers: Vec<u32> }>.
    private static func skipAllowedProposers(_ reader: inout BCSReader) -> Bool {
        switch reader.readByte() {
        case 0:
            return true
        case 1:
            guard reader.skip(8), let count = reader.readULEB128(),
                  count <= UInt64(reader.remaining / 4) else { return false }
            return reader.skip(Int(count) * 4)
        default:
            return false
        }
    }

    private static func skipValidDuring(_ reader: inout BCSReader) -> Bool {
        for _ in 0..<4 {
            guard let isSome = reader.readByte() else { return false }
            switch isSome {
            case 0: continue
            case 1: guard reader.skip(8) else { return false }
            default: return false
            }
        }
        guard reader.readULEB128() == 32 else { return false }
        return reader.skip(32 + 4)
    }

    /// ObjectArg = enum {
    ///   ImmOrOwnedObject(ObjectRef)(0),
    ///   SharedObject { id, initial_shared_version: u64, mutable: bool }(1),
    ///   Receiving(ObjectRef)(2)
    /// }
    private static func readObjectArg(_ reader: inout BCSReader) -> SuiPtbInput? {
        guard let objKind = reader.readULEB128() else { return nil }
        switch objKind {
        case 0, 2:
            // ObjectRef = ObjectID(32) + SequenceNumber(u64) + ObjectDigest(non-empty vec<u8>)
            guard let objectId = reader.readAddressHex(),
                  reader.skip(8),
                  let digestLen = reader.readCount(),
                  digestLen > 0,
                  reader.skip(digestLen) else { return nil }
            let kind: SuiPtbInput.ObjectKind = objKind == 0 ? .immOrOwnedObject : .receiving
            return .object(kind: kind, objectId: objectId, mutable: nil)
        case 1:
            // id(32) + initial_shared_version(u64) + mutable(bool)
            guard let objectId = reader.readAddressHex(),
                  reader.skip(8),
                  let mutableByte = reader.readByte() else { return nil }
            return .object(kind: .sharedObject, objectId: objectId, mutable: mutableByte != 0)
        default:
            return nil
        }
    }

    // MARK: - Commands

    private static func readCommands(_ reader: inout BCSReader) -> [SuiCommand]? {
        guard let count = reader.readCount() else { return nil }
        var commands: [SuiCommand] = []
        commands.reserveCapacity(count)
        for _ in 0..<count {
            guard let command = readCommand(&reader) else { return nil }
            commands.append(command)
        }
        return commands
    }

    /// Command enum: MoveCall(0), TransferObjects(1), SplitCoins(2),
    /// MergeCoins(3), Publish(4), MakeMoveVec(5), Upgrade(6).
    private static func readCommand(_ reader: inout BCSReader) -> SuiCommand? {
        guard let variant = reader.readULEB128() else { return nil }
        switch variant {
        case 0:
            return readMoveCall(&reader)
        case 1:
            // TransferObjects { objects: Vec<Argument>, address: Argument }
            guard let objects = readArguments(&reader),
                  let address = readArgument(&reader) else { return nil }
            return .transferObjects(objects: objects, address: address)
        case 2:
            // SplitCoins { coin: Argument, amounts: Vec<Argument> }
            guard let coin = readArgument(&reader),
                  let amounts = readArguments(&reader) else { return nil }
            return .splitCoins(coin: coin, amounts: amounts)
        case 3:
            // MergeCoins { destination: Argument, sources: Vec<Argument> }
            guard let destination = readArgument(&reader),
                  let sources = readArguments(&reader) else { return nil }
            return .mergeCoins(destination: destination, sources: sources)
        case 4:
            // Publish { modules: Vec<Vec<u8>>, dependencies: Vec<address> }
            guard let moduleCount = readByteVectorCount(&reader),
                  let depCount = readAddressVectorCount(&reader) else { return nil }
            return .publish(moduleCount: moduleCount, dependencyCount: depCount)
        case 5:
            // MakeMoveVec { type: Option<TypeTag>, elements: Vec<Argument> }
            guard let type = readOptionTypeTag(&reader),
                  let elements = readArguments(&reader) else { return nil }
            return .makeMoveVec(type: type.tag, elements: elements)
        case 6:
            // Upgrade { modules, dependencies, package: address, ticket: Argument }
            guard let moduleCount = readByteVectorCount(&reader),
                  let depCount = readAddressVectorCount(&reader),
                  let package = reader.readAddressHex(),
                  let ticket = readArgument(&reader) else { return nil }
            return .upgrade(moduleCount: moduleCount, dependencyCount: depCount, package: package, ticket: ticket)
        default:
            return nil
        }
    }

    /// ProgrammableMoveCall { package: address, module: String, function: String,
    /// type_arguments: Vec<TypeTag>, arguments: Vec<Argument> }.
    private static func readMoveCall(_ reader: inout BCSReader) -> SuiCommand? {
        guard let package = reader.readAddressHex(),
              let module = reader.readString(),
              let function = reader.readString(),
              let typeArguments = readTypeTagVector(&reader),
              let arguments = readArguments(&reader) else { return nil }
        return .moveCall(
            package: package,
            module: module,
            function: function,
            typeArguments: typeArguments,
            arguments: arguments
        )
    }

    private static func readByteVectorCount(_ reader: inout BCSReader) -> Int? {
        guard let count = reader.readCount() else { return nil }
        for _ in 0..<count {
            guard let len = reader.readCount(), reader.skip(len) else { return nil }
        }
        return count
    }

    private static func readAddressVectorCount(_ reader: inout BCSReader) -> Int? {
        guard let count = reader.readULEB128(), count <= UInt64(reader.remaining / 32) else { return nil }
        let intCount = Int(count)
        guard reader.skip(intCount * 32) else { return nil }
        return intCount
    }

    // MARK: - Arguments

    private static func readArguments(_ reader: inout BCSReader) -> [SuiArgument]? {
        guard let count = reader.readCount() else { return nil }
        var arguments: [SuiArgument] = []
        arguments.reserveCapacity(count)
        for _ in 0..<count {
            guard let argument = readArgument(&reader) else { return nil }
            arguments.append(argument)
        }
        return arguments
    }

    /// Argument = enum { GasCoin(0), Input(u16)(1), Result(u16)(2),
    /// NestedResult(u16, u16)(3) }. The indices are u16 LE, not ULEB.
    private static func readArgument(_ reader: inout BCSReader) -> SuiArgument? {
        guard let variant = reader.readULEB128() else { return nil }
        switch variant {
        case 0:
            return .gasCoin
        case 1:
            guard let index = reader.readU16() else { return nil }
            return .input(index: Int(index))
        case 2:
            guard let index = reader.readU16() else { return nil }
            return .result(index: Int(index))
        case 3:
            guard let commandIndex = reader.readU16(), let resultIndex = reader.readU16() else { return nil }
            return .nestedResult(commandIndex: Int(commandIndex), resultIndex: Int(resultIndex))
        default:
            return nil
        }
    }

    // MARK: - TypeTag

    private static let maxTypeTagDepth = 32

    private static func readTypeTagVector(_ reader: inout BCSReader, depth: Int = 0) -> [String]? {
        guard depth < maxTypeTagDepth, let count = reader.readCount() else { return nil }
        var tags: [String] = []
        tags.reserveCapacity(count)
        for _ in 0..<count {
            guard let tag = readTypeTag(&reader, depth: depth + 1) else { return nil }
            tags.append(tag)
        }
        return tags
    }

    /// Option<TypeTag> = enum { None(0), Some(TypeTag)(1) }. The outer optional
    /// signals a decode failure; the inner `tag` is `nil` for the `None` case.
    private static func readOptionTypeTag(_ reader: inout BCSReader) -> (tag: String?, present: Bool)? {
        guard let variant = reader.readULEB128() else { return nil }
        switch variant {
        case 0:
            return (tag: nil, present: false)
        case 1:
            guard let tag = readTypeTag(&reader) else { return nil }
            return (tag: tag, present: true)
        default:
            return nil
        }
    }

    /// Recursively decodes a `TypeTag` into its canonical
    /// `addr::module::Name<...>` string form (matching the Windows
    /// `typeArguments` strings).
    private static func readTypeTag(_ reader: inout BCSReader, depth: Int = 0) -> String? {
        guard depth < maxTypeTagDepth, let variant = reader.readULEB128() else { return nil }
        switch variant {
        case 0: return "bool"
        case 1: return "u8"
        case 2: return "u64"
        case 3: return "u128"
        case 4: return "address"
        case 5: return "signer"
        case 6:
            guard let inner = readTypeTag(&reader, depth: depth + 1) else { return nil }
            return "vector<\(inner)>"
        case 7:
            return readStructTag(&reader, depth: depth + 1)
        case 8: return "u16"
        case 9: return "u32"
        case 10: return "u256"
        default: return nil
        }
    }

    /// StructTag { address, module: String, name: String,
    /// type_params: Vec<TypeTag> }.
    private static func readStructTag(_ reader: inout BCSReader, depth: Int = 0) -> String? {
        guard depth < maxTypeTagDepth,
              let address = reader.readAddressHex(),
              let module = reader.readString(),
              let name = reader.readString(),
              let typeParams = readTypeTagVector(&reader, depth: depth + 1) else { return nil }
        let base = "\(address)::\(module)::\(name)"
        guard !typeParams.isEmpty else { return base }
        return "\(base)<\(typeParams.joined(separator: ", "))>"
    }
}

/// Minimal little-endian BCS byte reader.
struct BCSReader {
    private let bytes: [UInt8]
    private(set) var offset: Int = 0

    init(data: Data) {
        self.bytes = [UInt8](data)
    }

    var remaining: Int { bytes.count - offset }

    mutating func skip(_ count: Int) -> Bool {
        guard count >= 0, remaining >= count else { return false }
        offset += count
        return true
    }

    mutating func readByte() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func readU16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        let value = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        offset += 2
        return value
    }

    mutating func readU64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << (8 * i)
        }
        offset += 8
        return value
    }

    mutating func readAddressHex() -> String? {
        guard remaining >= 32 else { return nil }
        let slice = bytes[offset..<offset + 32]
        offset += 32
        return "0x" + slice.map { String(format: "%02x", $0) }.joined()
    }

    /// Reads a ULEB128 count bounded by remaining bytes so narrowing to `Int` cannot trap.
    mutating func readCount() -> Int? {
        guard let len = readULEB128(), len <= UInt64(remaining) else { return nil }
        return Int(len)
    }

    /// Reads a ULEB128-length-prefixed byte vector and returns its bytes.
    mutating func readBytesVec() -> Data? {
        guard let count = readCount() else { return nil }
        let slice = bytes[offset..<offset + count]
        offset += count
        return Data(slice)
    }

    /// Reads a ULEB128-length-prefixed UTF-8 string.
    mutating func readString() -> String? {
        guard let data = readBytesVec() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Reads a canonical unsigned LEB128 vector-length / enum-discriminant.
    mutating func readULEB128() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard let byte = readByte() else { return nil }
            if shift == 63 && byte > 1 { return nil }
            if shift > 0 && byte == 0 { return nil }
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift >= 64 { return nil }
        }
        return result
    }
}
