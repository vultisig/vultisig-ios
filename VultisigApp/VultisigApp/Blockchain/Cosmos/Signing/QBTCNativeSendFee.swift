//
//  QBTCNativeSendFee.swift
//  VultisigApp
//

import BigInt
import Foundation

enum QBTCNativeSendFee {
    static let fallback: UInt64 = 7_500
    private static let maxFee = BigUInt(fallback) * 10

    /// Price the signed gas limit in QBTC base units, rounding fractional fees up.
    static func amount(minimumGasPrice: String?, gasLimit: UInt64) -> UInt64 {
        for entry in (minimumGasPrice ?? "").split(separator: ",") {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasSuffix("qbtc") else { continue }
            let price = String(trimmed.dropLast(4))
            guard price.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil else { continue }

            let parts = price.split(separator: ".")
            let decimalPlaces = parts.count == 2 ? parts[1].count : 0
            guard let numerator = BigUInt(parts.joined()) else { continue }

            let denominator = BigUInt(10).power(decimalPlaces)
            let fee = (numerator * BigUInt(gasLimit) + denominator - 1) / denominator
            guard fee > 0, fee <= maxFee else { return fallback }
            return UInt64(exactly: fee) ?? fallback
        }
        return fallback
    }
}
