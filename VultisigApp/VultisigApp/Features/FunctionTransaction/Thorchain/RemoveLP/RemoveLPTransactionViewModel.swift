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

    private let fetchInboundAddresses: ThorchainLPDestinationResolver.InboundAddressFetch

    init(
        coin: Coin,
        vault: Vault,
        position: LPPosition,
        fetchInboundAddresses: @escaping ThorchainLPDestinationResolver.InboundAddressFetch
            = ThorchainLPDestinationResolver.live
    ) {
        self.coin = coin
        self.vault = vault
        self.position = position
        self.fetchInboundAddresses = fetchInboundAddresses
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

    /// The builder, unless THORChain has paused LP actions on the pool's
    /// chain (`chain_lp_actions_paused`, thornode's `IsLPPaused`). Any other
    /// refusal fails the native tx for at most its fee, so it is not checked
    /// here, and a failed read lets the withdraw through. THORChain's own
    /// pools have no inbound address and skip the check. This is the Continue path.
    @MainActor
    func prepareTransactionBuilder() async -> TransactionBuilder? {
        guard !isLoading, let builder = transactionBuilder, let poolName = position.poolName else { return nil }
        guard coin.chain == .thorChain else { return builder }

        isLoading = true
        defer { isLoading = false }
        withdrawRefusal = nil

        let poolChain = ThorchainLPDepositChecks.poolChain(of: poolName)
        let inbound = await fetchInboundAddresses(true).first { $0.chain.uppercased() == poolChain }
        guard inbound?.chain_lp_actions_paused != true else {
            withdrawRefusal = String(format: "inboundPaused".localized, poolChain)
            return nil
        }
        return builder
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
