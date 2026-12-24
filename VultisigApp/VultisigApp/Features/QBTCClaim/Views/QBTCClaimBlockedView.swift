//
//  QBTCClaimBlockedView.swift
//  VultisigApp
//
//  Banner shown when the claim flow can't proceed: SecureVault not
//  supported (v1), kill-switch closed, missing coin, unsupported BTC
//  address, or no claimable UTXOs.
//

import SwiftUI

struct QBTCClaimBlockedView: View {
    let reason: QBTCClaimBlockedReason
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: iconName)
                .font(.system(size: 40))
                .foregroundStyle(Theme.colors.alertWarning)
            Text(title)
                .font(Theme.fonts.bodyMMedium)
                .foregroundStyle(Theme.colors.textPrimary)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(Theme.fonts.bodySRegular)
                .foregroundStyle(Theme.colors.textTertiary)
                .multilineTextAlignment(.center)
            if reason == .snapshotLoading || reason == .snapshotCheckFailed {
                PrimaryButton(title: "tryAgain".localized, action: onRetry)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var iconName: String {
        switch reason {
        case .unsupportedVaultType:
            return "exclamationmark.shield.fill"
        case .unsupportedBtcAddress:
            return "exclamationmark.triangle.fill"
        case .killSwitchClosed, .utxoFetchFailed, .snapshotCheckFailed:
            return "lock.fill"
        case .missingCoin:
            return "questionmark.circle.fill"
        case .noUtxos:
            return "tray.fill"
        case .awaitingConfirmations, .snapshotLoading:
            return "clock.fill"
        }
    }

    private var title: String {
        switch reason {
        case .unsupportedVaultType:
            return "qbtcClaimUnsupportedVaultTitle".localized
        case .killSwitchClosed:
            return "qbtcClaimUnavailableTitle".localized
        case .snapshotLoading:
            return "qbtcClaimSnapshotLoadingTitle".localized
        case .snapshotCheckFailed:
            return "qbtcClaimFailedToLoadTitle".localized
        case .missingCoin:
            return "qbtcClaimMissingCoinTitle".localized
        case .unsupportedBtcAddress:
            return "qbtcClaimUnsupportedAddressTitle".localized
        case .utxoFetchFailed:
            return "qbtcClaimFailedToLoadTitle".localized
        case .noUtxos:
            return "qbtcClaimNoUtxosTitle".localized
        case .awaitingConfirmations:
            return "qbtcClaimAwaitingConfirmationsTitle".localized
        }
    }

    private var detail: String {
        switch reason {
        case .unsupportedVaultType:
            return "qbtcClaimUnsupportedVaultDetail".localized
        case .killSwitchClosed:
            return "qbtcClaimUnavailableDetail".localized
        case .snapshotLoading:
            return "qbtcClaimSnapshotLoadingDetail".localized
        case .snapshotCheckFailed:
            return "qbtcClaimSnapshotCheckFailedDetail".localized
        case .missingCoin(let chainName):
            return String(format: "qbtcClaimMissingCoinDetail".localized, chainName)
        case .unsupportedBtcAddress(let detail):
            return detail
        case .utxoFetchFailed(let message):
            return message
        case .noUtxos:
            return "qbtcClaimNoUtxosDetail".localized
        case .awaitingConfirmations:
            return "qbtcClaimAwaitingConfirmationsDetail".localized
        }
    }
}
