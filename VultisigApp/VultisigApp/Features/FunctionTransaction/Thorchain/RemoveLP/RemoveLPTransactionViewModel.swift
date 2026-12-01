//
//  RemoveLPTransactionViewModel.swift
//  VultisigApp
//
//  Created by Gaston Mazzeo on 31/10/2025.
//

import Foundation
import Combine

final class RemoveLPTransactionViewModel: ObservableObject {
    let coin: Coin
    let vault: Vault
    let position: LPPosition

    /// The balance the native fee needs. A withdraw attaches no coins: thornode
    /// gives any RUNE it carries to the reserve.
    var requiredFeeBalance: Decimal {
        switch coin.chain {
        case .thorChain:
            0.02
        case .mayaChain:
            0
        default:
            0
        }
    }

    @Published var percentageSelected: Double? = 100
    @Published var feeError: String? = nil
    @Published private(set) var withdrawRefusal: String?
    @Published var isLoading = false
    @Published var validForm = false

    private let reads: ThorchainLPDepositReads

    init(
        coin: Coin,
        vault: Vault,
        position: LPPosition,
        reads: ThorchainLPDepositReads = .live
    ) {
        self.coin = coin
        self.vault = vault
        self.position = position
        self.reads = reads
    }

    var transactionBuilder: TransactionBuilder? {
        guard validForm, let poolName = position.poolName else { return nil }
        return RemoveLPTransactionBuilder(
            coin: coin,
            amount: Decimal.zero.formatToDecimal(digits: coin.decimals),
            poolName: poolName,
            poolUnits: position.poolUnits ?? .empty,
            percentage: percentageSelected ?? 100,
            sendMaxAmount: false
        )
    }

    /// The builder, once a THORChain withdraw is confirmed not to be refused
    /// for its pool's chain. This is the Continue path.
    @MainActor
    func prepareTransactionBuilder() async -> TransactionBuilder? {
        guard !isLoading, let builder = transactionBuilder, let poolName = position.poolName else { return nil }
        guard coin.chain == .thorChain else { return builder }

        isLoading = true
        defer { isLoading = false }
        withdrawRefusal = nil

        let poolChain = ThorchainLPDepositChecks.poolChain(of: poolName)
        guard poolChain.isNotEmpty, poolName.contains(".") else {
            withdrawRefusal = "removeLpChecksUnavailable".localized
            return nil
        }
        do {
            let keys = ThorchainLPDepositChecks.withdrawPauseKeys(chain: poolChain)
            let isPaused = try await ThorchainLPDepositChecks.isAnyHaltActive(keys, reads: reads)
            guard !isPaused else {
                withdrawRefusal = String(format: "inboundPaused".localized, poolChain)
                return nil
            }
            return builder
        } catch {
            if !Task.isCancelled {
                withdrawRefusal = "removeLpChecksUnavailable".localized
            }
            return nil
        }
    }

    func onLoad() {
        if coin.balanceDecimal < requiredFeeBalance {
            feeError = String(
                format: "removeLPDustAmountError".localized,
                AmountFormatter.formatCryptoAmount(value: requiredFeeBalance, coin: coin.toCoinMeta())
            )
            validForm = false
        } else {
            validForm = true
        }
    }
}
