//
//  FastVaultAlreadyExistsSheet.swift
//  VultisigApp
//

import SwiftUI

/// Shown when a Fast seed-phrase import would overwrite the server share of an
/// existing vault. There is deliberately no way to continue from here.
struct FastVaultAlreadyExistsSheet: View, BottomSheetProperties {
    let onBack: () -> Void

    var bgColor: Color? { Theme.colors.bgPrimary }

    var body: some View {
        VStack(spacing: 24) {
            Icon(.triangleWarning, color: Theme.colors.alertWarning, size: 24)

            VStack(spacing: 12) {
                Text("fastVaultAlreadyExistsTitle".localized)
                    .foregroundStyle(Theme.colors.textPrimary)
                    .font(Theme.fonts.title2)

                Text("fastVaultAlreadyExistsDescription".localized)
                    .foregroundStyle(Theme.colors.textTertiary)
                    .font(Theme.fonts.bodySMedium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            PrimaryButton(title: "back".localized, action: onBack)
        }
        .padding(.bottom, 16)
    }
}

#Preview {
    FastVaultAlreadyExistsSheet(onBack: {})
        .background(Theme.colors.bgPrimary)
}
