//
//  MLDSALevel.swift
//  VultisigApp
//
//  FIPS 204 parameter set for post-quantum keygen and keysign.
//

import vscore

enum MLDSALevel {
    /// ML-DSA-65: 1952-byte public keys, 3309-byte signatures. Every co-signer
    /// (desktop, extension, Android, SDK, VultiServer) must use the same level;
    /// a key share refuses a signing setup at any other level, so ML-DSA-65
    /// shares generated before this change can no longer sign.
    static let current: MldsaSecurityLevel = vscore.MlDsa65
}
