//
//  BitcoinSignedMessage.swift
//  VultisigApp
//
//  BIP-137 "Bitcoin Signed Message" encoding: the envelope a wallet's
//  "Sign message" hashes, its double-SHA256 digest, and the 65-byte compact
//  signature format. Shared by the QBTC claim and Bitcoin dApp `signMessage`.
//  Mirrors `customMessage/bitcoin.ts` in vultisig-windows.
//

import Foundation
import WalletCore

enum BitcoinSignedMessageError: LocalizedError, Equatable {
    case messageTooLong(Int)
    case invalidRecoveryID(String)
    case invalidScalar

    var errorDescription: String? {
        switch self {
        case .messageTooLong(let length):
            return String(format: "bitcoinMessageErrorTooLong".localized, String(length))
        case .invalidRecoveryID(let value):
            return String(format: "bitcoinMessageErrorInvalidRecoveryId".localized, value)
        case .invalidScalar:
            return "bitcoinMessageErrorInvalidSignature".localized
        }
    }
}

enum BitcoinSignedMessage {
    private static let magic = Data("Bitcoin Signed Message:\n".utf8)

    /// `varstr(magic)`: every envelope starts with these 25 bytes.
    private static let envelopePrefix = Data([UInt8(magic.count)]) + magic

    /// secp256k1 group order, big-endian; a compact signature's `r` and `s`
    /// lie in [1, n).
    private static let curveOrder: [UInt8] = [
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe,
        0xba, 0xae, 0xdc, 0xe6, 0xaf, 0x48, 0xa0, 0x3b, 0xbf, 0xd2, 0x5e, 0x8c, 0xd0, 0x36, 0x41, 0x41
    ]

    /// Address types a BIP-137 header can name, with each one's header base.
    enum AddressKind {
        case p2pkh
        case p2wpkh

        var headerBase: UInt8 {
            switch self {
            case .p2pkh: return 31
            case .p2wpkh: return 39
            }
        }
    }

    /// `varstr(magic) || varstr(message)`: the bytes a Bitcoin wallet hashes.
    static func envelope(of message: Data) throws -> Data {
        var result = envelopePrefix
        result.append(try compactSize(message.count))
        result.append(message)
        return result
    }

    /// SHA256d of the envelope around `message`.
    static func digest(of message: Data) throws -> Data {
        doubleSHA256(try envelope(of: message))
    }

    /// SHA256(SHA256(bytes)).
    static func doubleSHA256(_ bytes: Data) -> Data {
        Hash.sha256(data: Hash.sha256(data: bytes))
    }

    /// The message inside a well-formed envelope, or nil when `payload` is not
    /// exactly one envelope with a minimally encoded length.
    static func unwrap(_ payload: Data) -> Data? {
        let bytes = [UInt8](payload)
        guard bytes.starts(with: envelopePrefix) else { return nil }
        let rest = Array(bytes.dropFirst(envelopePrefix.count))
        guard let length = decodeCompactSize(rest),
              length.value == rest.count - length.size else { return nil }
        return Data(rest.dropFirst(length.size))
    }

    /// Encodes an MPC ECDSA signature as a 65-byte BIP-137 compact signature:
    /// a header carrying the address kind and recovery ID, then 32-byte `r`
    /// and `s`. `recoveryID` is the hex string the DKLS round returns.
    static func compactSignature(rHex: String, sHex: String, recoveryID: String, kind: AddressKind) throws -> Data {
        guard (1...2).contains(recoveryID.count),
              isASCIIHex(recoveryID),
              let recovery = UInt8(recoveryID, radix: 16),
              recovery <= 3 else {
            throw BitcoinSignedMessageError.invalidRecoveryID(recoveryID)
        }
        var result = Data([kind.headerBase + recovery])
        result.append(try scalar(rHex))
        result.append(try scalar(sHex))
        return result
    }

    /// `[0-9a-fA-F]+` only: `Character.isHexDigit` also admits full-width
    /// digits, and integer parsing admits a leading `+`.
    static func isASCIIHex(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) }
    }

    // MARK: - Private

    private static func scalar(_ hex: String) throws -> Data {
        guard (1...64).contains(hex.count),
              isASCIIHex(hex),
              let value = Data(hexString: String(repeating: "0", count: 64 - hex.count) + hex),
              value.count == 32,
              value.contains(where: { $0 != 0 }),
              // Equal-length big-endian bytes: lexicographic order is numeric order.
              value.lexicographicallyPrecedes(curveOrder) else {
            throw BitcoinSignedMessageError.invalidScalar
        }
        return value
    }

    /// Bitcoin's CompactSize, little-endian after the marker byte.
    private static func compactSize(_ length: Int) throws -> Data {
        switch length {
        case ..<0xfd:
            return Data([UInt8(length)])
        case ...0xffff:
            return Data([0xfd] + littleEndian(length, byteCount: 2))
        case ...0xffff_ffff:
            return Data([0xfe] + littleEndian(length, byteCount: 4))
        default:
            throw BitcoinSignedMessageError.messageTooLong(length)
        }
    }

    /// Only the minimal encoding is accepted, so a payload has a single reading.
    private static func decodeCompactSize(_ bytes: [UInt8]) -> (value: Int, size: Int)? {
        guard let marker = bytes.first else { return nil }
        switch marker {
        case ..<0xfd:
            return (Int(marker), 1)
        case 0xfd where bytes.count >= 3:
            let value = readLittleEndian(bytes[1..<3])
            return value >= 0xfd ? (value, 3) : nil
        case 0xfe where bytes.count >= 5:
            let value = readLittleEndian(bytes[1..<5])
            return value > 0xffff ? (value, 5) : nil
        default:
            return nil
        }
    }

    private static func littleEndian(_ value: Int, byteCount: Int) -> [UInt8] {
        (0..<byteCount).map { UInt8((value >> ($0 * 8)) & 0xff) }
    }

    private static func readLittleEndian(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}
