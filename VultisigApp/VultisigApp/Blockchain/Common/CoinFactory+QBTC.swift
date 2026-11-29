//
//  CoinFactory+QBTC.swift
//  VultisigApp
//

import Foundation
import WalletCore
import CryptoKit

extension CoinFactory {

    /// Creates a Coin for QBTC chain using the vault's ML-DSA-65 public key.
    /// Address derivation: Bech32("qbtc", SHA256(mldsa_pubkey_bytes)[:20])
    static func createMLDSACoin(asset: CoinMeta, publicKeyMLDSA44: String) throws -> Coin {
        let address = try generateQBTCAddress(publicKeyMLDSA44: publicKeyMLDSA44)
        return Coin(asset: asset, address: address, hexPublicKey: publicKeyMLDSA44)
    }

    /// Generates a QBTC Bech32 address from an ML-DSA-65 public key:
    /// Bech32("qbtc", SHA256(pubkey_bytes)[:20]), the QBTC chain's ML-DSA-65
    /// address scheme. Matches `deriveQbtcAddress` in vultisig-sdk.
    static func generateQBTCAddress(publicKeyMLDSA44: String) throws -> String {
        guard let pubKeyData = Data(hexString: publicKeyMLDSA44), !pubKeyData.isEmpty else {
            throw Errors.invalidPublicKey(pubKey: "MLDSA public key is invalid: \(publicKeyMLDSA44)")
        }

        // The first 20 bytes of SHA256(pubkey) are the account address.
        let addressBytes = Hash.sha256(data: pubKeyData).prefix(20)

        return Bech32.encode(hrp: "qbtc", data: addressBytes)
    }
}
