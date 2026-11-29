//
//  QBTCClaimConfig.swift
//  VultisigApp
//
//  Single source of truth for QBTC claim constants.
//  Mirrors the SDK + windows references — keep these aligned.
//

import Foundation

/// Single source of truth for the QBTC Cosmos chain-id, shared by the claim,
/// staking, and signing paths. QBTC reached mainnet, so the chain-id is `qbtc`
/// (the prior `qbtc-testnet` value is no longer used in production). NOTE: this
/// is the chain-**id**, distinct from the bech32 HRP / denom / logo string which
/// is also `"qbtc"` but unrelated and defined elsewhere.
enum QBTCChain {
    static let chainID = "qbtc"
}

enum QBTCClaimConfig {
    static let chainId = QBTCChain.chainID

    static let maxClaimUtxos = 50

    /// Wall-clock budget for proof generation. The chain's PLONK prover is slow.
    static let proofServiceTimeoutSeconds: TimeInterval = 300
}
