//
//  QBTCClaimMessage.swift
//  VultisigApp
//
//  The message a QBTC claim's Bitcoin key signs: the BIP-137 "Bitcoin Signed
//  Message" digest of `qbtc-claim-v1|<chain-id>|<bitcoin address>|<qbtc address>`.
//  Mirrors `computeClaimHashes.ts` in vultisig-sdk byte for byte; the chain
//  rebuilds the same text in `ClaimMessageText` (`x/qbtc/zk/message.go`).
//

import Foundation

enum QBTCClaimMessageError: LocalizedError, Equatable {
    case unsupportedAddressType(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedAddressType(let address):
            return String(format: "qbtcClaimErrorUnsupportedAddressType".localized, address)
        }
    }
}

enum QBTCClaimMessage {
    /// Must match `ClaimMessageVersion` on the chain (`x/qbtc/zk/message.go`).
    static let version = "qbtc-claim-v1"

    /// The one-line claim text a Bitcoin key signs as a BIP-137 message.
    /// `qbtcAddress` is the destination: the vault's own QBTC address.
    static func text(chainId: String, bitcoinAddress: String, qbtcAddress: String) -> String {
        [version, chainId, bitcoinAddress, qbtcAddress].joined(separator: "|")
    }

    /// The 32-byte digest the claim's BTC ECDSA round signs. Both addresses
    /// must come from the vault's own keys, never from the wire, so a
    /// co-signer derives the identical digest. Throws for address types the
    /// chain cannot verify (anything but P2PKH and P2WPKH).
    static func digest(chainId: String, bitcoinAddress: String, qbtcAddress: String) throws -> Data {
        guard try BtcAddressType.detect(bitcoinAddress).isClaimable else {
            throw QBTCClaimMessageError.unsupportedAddressType(bitcoinAddress)
        }
        return try BitcoinSignedMessage.digest(
            of: Data(text(chainId: chainId, bitcoinAddress: bitcoinAddress, qbtcAddress: qbtcAddress).utf8)
        )
    }
}
