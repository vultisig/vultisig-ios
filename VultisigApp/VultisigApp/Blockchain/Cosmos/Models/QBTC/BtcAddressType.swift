//
//  BtcAddressType.swift
//  VultisigApp
//
//  Bitcoin address types the QBTC claim flow recognises, and which of
//  them a claim can spend.
//

import Foundation

enum BtcAddressType {
    case p2pkh
    case p2wpkh
    case p2shP2wpkh
    case p2wsh
    case p2tr

    /// Whether a QBTC claim can spend this address type. The chain recovers
    /// the claimed address's Hash160 from the BIP-137 signature's compressed
    /// key, which only P2PKH and P2WPKH commit to directly.
    var isClaimable: Bool {
        claimSignatureKind != nil
    }

    /// The BIP-137 header kind a claim signature carries for this address.
    var claimSignatureKind: BitcoinSignedMessage.AddressKind? {
        switch self {
        case .p2pkh:
            return .p2pkh
        case .p2wpkh:
            return .p2wpkh
        case .p2shP2wpkh, .p2wsh, .p2tr:
            return nil
        }
    }
}

enum BtcAddressTypeError: LocalizedError {
    case unsupportedAddressFormat(String)
    case testnetNotSupported(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedAddressFormat(let address):
            return "Unsupported Bitcoin address format: \(address)"
        case .testnetNotSupported(let address):
            return "Testnet Bitcoin addresses are not supported for QBTC claim: \(address)"
        }
    }
}

// Detection rules mirror vultisig-sdk/.../detectBtcAddressType.ts.
// | Format               | Type        |
// | `1...`               | P2PKH       |
// | `3...`               | P2SH-P2WPKH |
// | `bc1q...` (42 chars) | P2WPKH      |
// | `bc1q...` (62 chars) | P2WSH       |
// | `bc1p...` (62 chars) | P2TR        |
// Testnet (`tb1...`) is rejected — the chain does not support it today.
extension BtcAddressType {
    static func detect(_ address: String) throws -> BtcAddressType {
        if address.hasPrefix("tb1") {
            throw BtcAddressTypeError.testnetNotSupported(address)
        }

        if address.hasPrefix("1") {
            return .p2pkh
        }

        if address.hasPrefix("3") {
            return .p2shP2wpkh
        }

        if address.hasPrefix("bc1p") {
            guard address.count == 62 else {
                throw BtcAddressTypeError.unsupportedAddressFormat(address)
            }
            return .p2tr
        }

        if address.hasPrefix("bc1q") {
            switch address.count {
            case 42:
                return .p2wpkh
            case 62:
                return .p2wsh
            default:
                throw BtcAddressTypeError.unsupportedAddressFormat(address)
            }
        }

        throw BtcAddressTypeError.unsupportedAddressFormat(address)
    }
}
