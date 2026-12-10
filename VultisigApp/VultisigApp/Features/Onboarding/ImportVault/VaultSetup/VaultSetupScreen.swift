//
//  VaultSetupScreen.swift
//  VultisigApp
//
//  Created by Gaston Mazzeo on 02/12/2025.
//

import SwiftData
import SwiftUI

struct VaultSetupScreen: View {
    let tssType: TssType
    let keyImportInput: KeyImportInput?
    let setupType: KeyImportSetupType

    enum FocusedField {
        case name, email, password, passwordConfirm
    }

    @StateObject private var viewModel: VaultSetupViewModel

    @State private var currentStep = 0
    @State private var navigatingForward = true
    @State private var showReferralSheet = false
    @State private var showPasswordTooltip = false
    @State private var showVaultAlreadyExists = false
    @State private var serverVaultCheck: Task<Void, Never>?
    @FocusState private var focusedField: FocusedField?
    @Environment(\.router) var router
    @Environment(\.modelContext) var modelContext

    init(
        tssType: TssType,
        keyImportInput: KeyImportInput?,
        setupType: KeyImportSetupType? = nil,
        skipsServerVaultCheck: Bool = false
    ) {
        self.tssType = tssType
        self.keyImportInput = keyImportInput
        self.setupType = setupType ?? .fast
        _viewModel = StateObject(wrappedValue: VaultSetupViewModel(
            setupType: setupType ?? .fast,
            skipsServerVaultCheck: skipsServerVaultCheck
        ))
    }

    private var stepIcons: [ImageResource] {
        var icons: [ImageResource] = [.feather]
        if viewModel.showFastSignFields {
            icons.append(contentsOf: [.envelopeFilled, .lockPassword])
        }
        return icons
    }

    private var totalSteps: Int {
        stepIcons.count
    }

    private var isLastStep: Bool {
        currentStep >= totalSteps - 1
    }

    private var isCurrentStepValid: Bool {
        isStepValid(at: currentStep)
    }

    private func isStepValid(at step: Int) -> Bool {
        switch step {
        case 0:
            return viewModel.nameField.valid
        case 1:
            return viewModel.emailField.valid
        case 2:
            return viewModel.passwordField.valid
                && viewModel.passwordConfirmField.valid
        default:
            return false
        }
    }

    private func canNavigateToStep(_ target: Int) -> Bool {
        guard target >= 0, target < totalSteps, target != currentStep else { return false }
        return (0 ..< target).allSatisfy { isStepValid(at: $0) }
    }

    // MARK: - Body

    var body: some View {
        Screen {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        stepIndicator
                            .padding(.top, 24)
                            .padding(.bottom, 24)

                        stepContent
                    }
                }

                Spacer()

                PrimaryButton(
                    title: isLastStep && isCurrentStepValid
                        ? "createVault".localized
                        : "next".localized,
                    isLoading: serverVaultCheck != nil
                ) {
                    onContinue()
                }
            }
            .overlay(alignment: .top) {
                if showPasswordTooltip {
                    tooltipOverlay
                }
            }
        }
        .screenEdgeInsets(.init(leading: 24, trailing: 24))
        .screenBackButtonHidden(true)
        .screenToolbar {
            CustomToolbarItem(placement: .leading) {
                ToolbarButton(image: .chevronLeft) {
                    handleBack()
                } iconContent: { _ in
                    Icon(.chevronLeft, color: Theme.colors.textPrimary, size: 20)
                        .offset(x: -1)
                }
            }
            CustomToolbarItem(placement: .trailing, hideSharedBackground: true) {
                referralButton
            }
        }
        .navigationBarBackButtonHidden(true)
        .onSubmit {
            onContinue()
        }
        .crossPlatformSheet(isPresented: $showReferralSheet) {
            ReferralCodeSheet(
                isPresented: $showReferralSheet,
                viewModel: viewModel
            )
            .sheetStyle()
            .applySheetSize()
        }
        .bottomSheet(isPresented: $showVaultAlreadyExists, dismissable: false) {
            FastVaultAlreadyExistsSheet {
                showVaultAlreadyExists = false
            }
        }
        // On dismissal rather than in the button, so the macOS close button goes back too.
        .onChange(of: showVaultAlreadyExists) { _, isPresented in
            if !isPresented {
                navigateBackToDevicesSelection()
            }
        }
        .onDisappear {
            cancelServerVaultCheck()
        }
        .onLoad {
            viewModel.onLoad()
            viewModel.nameField.value = Vault.getUniqueVaultName(modelContext: modelContext, setupType: setupType)
            focusedField = .name
        }
    }

    // MARK: - Step Indicator

    private var stepIndicator: some View {
        HStack(spacing: 12) {
            ForEach(Array(stepIcons.enumerated()), id: \.offset) { index, icon in
                if index > 0 {
                    // Off the scale on purpose: the fillet on a 16×1 hairline
                    // joining two step icons. A line, not a surface — no step of
                    // the scale describes it, and at 1pt thick the corner is
                    // already past the clamp, so the connector renders fully
                    // round whatever number is written here.
                    RoundedRectangle(cornerRadius: 1) // swiftlint:disable:this no_raw_corner_radius
                        .fill(Theme.colors.border)
                        .frame(width: 16, height: 1)
                }
                Button {
                    navigateToStep(index)
                } label: {
                    VaultSetupStepIcon(state: stepState(for: index), icon: icon)
                }
                .buttonStyle(.plain)
                .disabled(!canNavigateToStep(index))
            }
        }
    }

    private func stepState(for index: Int) -> VaultSetupStepState {
        if index < currentStep { return .valid }
        if index == currentStep { return .active }
        return .inactive
    }

    // MARK: - Step Content

    private var stepContent: some View {
        Group {
            switch currentStep {
            case 0:
                nameStep
            case 1:
                emailStep
            case 2:
                passwordStep
            default:
                EmptyView()
            }
        }
        .transition(.asymmetric(
            insertion: .move(edge: navigatingForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: navigatingForward ? .leading : .trailing).combined(with: .opacity)
        ))
    }

    private var nameStep: some View {
        VStack(spacing: 20) {
            stepHeader(
                title: "nameYourVault".localized,
                subtitle: "newWalletNameDescription".localized
            )

            CommonTextField(
                text: $viewModel.nameField.value,
                placeholder: viewModel.nameField.placeholder,
                error: $viewModel.nameField.error,
                isValid: isValidBinding(for: viewModel.nameField)
            )
            .focused($focusedField, equals: .name)
        }
    }

    private var emailStep: some View {
        VStack(spacing: 20) {
            stepHeader(
                title: "enterYourEmail".localized,
                subtitle: "enterVaultEmail".localized
            )

            CommonTextField(
                text: $viewModel.emailField.value,
                placeholder: viewModel.emailField.placeholder ?? .empty,
                error: $viewModel.emailField.error,
                isValid: isValidBinding(for: viewModel.emailField)
            )
            .focused($focusedField, equals: .email)
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
            #endif
        }
    }

    private var passwordStep: some View {
        VStack(spacing: 20) {
            passwordStepHeader

            VStack(spacing: 16) {
                SecureTextField(
                    value: $viewModel.passwordField.value,
                    placeholder: viewModel.passwordField.placeholder,
                    error: $viewModel.passwordField.error,
                    isValid: isValidBinding(for: viewModel.passwordField)
                )
                .focused($focusedField, equals: .password)

                SecureTextField(
                    value: $viewModel.passwordConfirmField.value,
                    placeholder: viewModel.passwordConfirmField.placeholder,
                    error: $viewModel.passwordConfirmField.error,
                    isValid: isValidBinding(for: viewModel.passwordConfirmField)
                )
                .focused($focusedField, equals: .passwordConfirm)
            }
        }
    }

    private func stepHeader(title: String, subtitle: String) -> some View {
        VStack(spacing: 12) {
            Text(title)
                .font(Theme.fonts.title1)
                .foregroundStyle(Theme.colors.textPrimary)
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(Theme.fonts.bodySMedium)
                .foregroundStyle(Theme.colors.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var passwordStepHeader: some View {
        VStack(spacing: 12) {
            Text("chooseAPassword".localized)
                .font(Theme.fonts.title1)
                .foregroundStyle(Theme.colors.textPrimary)
                .multilineTextAlignment(.center)

            passwordSubtitle
        }
    }

    private var passwordSubtitle: some View {
        var attributed = AttributedString("choosePasswordDescription".localized)
        attributed.font = Theme.fonts.bodySMedium
        attributed.foregroundColor = Theme.colors.textTertiary

        if let range = attributed.range(of: "choosePasswordHighlight".localized) {
            attributed[range].foregroundColor = Theme.colors.textPrimary
        }

        return (
            Text(attributed) + Text(" \(Image(systemName: "info.circle.fill"))")
                .foregroundStyle(Theme.colors.textPrimary)
                .font(.callout)
        )
        .multilineTextAlignment(.center)
        .onTapGesture {
            withAnimation(.interpolatingSpring) {
                showPasswordTooltip.toggle()
            }
        }
    }

    private var tooltipOverlay: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.interpolatingSpring) {
                        showPasswordTooltip = false
                    }
                }

            Tooltip(text: "choosePasswordTooltip".localized)
                .padding(.top, 180)
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .top)))
        }
    }

    private func isValidBinding(for field: FormField) -> Binding<Bool?> {
        Binding<Bool?>(
            get: { field.touched ? field.valid : nil },
            set: { _ in }
        )
    }

    // MARK: - Referral Button

    private var referralButton: some View {
        Button {
            showReferralSheet = true
        } label: {
            referralButtonLabel
        }
        .buttonStyle(.plain)
        .background(
            Theme.radius.md.shape
                .fill(Theme.colors.bgSurface2)
                .stroke(Theme.colors.borderExtraLight.opacity(0.3), lineWidth: 1)
        )
    }

    private var referralButtonLabel: some View {
        HStack(spacing: 4) {
            if !viewModel.referralField.value.isEmpty && viewModel.referralField.valid {
                Icon(
                    .check,
                    color: Theme.colors.alertSuccess,
                    size: 16
                )

                Text("referralAdded".localized)
                    .font(Theme.fonts.caption12)
                    .foregroundStyle(Theme.colors.textPrimary)
            } else {
                Text("addReferral".localized)
                    .font(Theme.fonts.caption12)
                    .foregroundStyle(Theme.colors.textPrimary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Actions

    private func handleBack() {
        if currentStep > 0 {
            navigateToStep(currentStep - 1)
        } else {
            router.navigateBack { route in
                if let onboardingRoute = route as? OnboardingRoute,
                   case .vaultSetupInformation = onboardingRoute {
                    return true
                }
                return false
            }
        }
    }

    private func navigateToStep(_ target: Int) {
        guard canNavigateToStep(target) else { return }

        cancelServerVaultCheck()
        focusedField = nil
        navigatingForward = target > currentStep

        withAnimation(.easeInOut(duration: 0.3)) {
            currentStep = target
        }
        focusNextStepField()
    }

    private func onContinue() {
        guard isCurrentStepValid, serverVaultCheck == nil else { return }

        if isLastStep {
            serverVaultCheck = Task {
                let exists = await viewModel.hasServerVault(keyImportInput: keyImportInput)
                guard !Task.isCancelled else { return }
                serverVaultCheck = nil
                if exists {
                    focusedField = nil
                    showVaultAlreadyExists = true
                } else {
                    startKeygen()
                }
            }
        } else {
            focusedField = nil
            navigatingForward = true

            withAnimation(.easeInOut(duration: 0.3)) {
                currentStep += 1
            }
            focusNextStepField()
        }
    }

    private func cancelServerVaultCheck() {
        serverVaultCheck?.cancel()
        serverVaultCheck = nil
    }

    private func startKeygen() {
        let selectedTab: SetupVaultState = setupType == .fast ? .fast : .secure
        router.navigate(to: KeygenRoute.peerDiscovery(
            tssType: tssType,
            vault: viewModel.getVault(keyImportInput: keyImportInput),
            selectedTab: selectedTab,
            fastSignConfig: viewModel.showFastSignFields ? viewModel.fastConfig : nil,
            keyImportInput: keyImportInput,
            setupType: setupType,
            singleKeygenType: nil
        ))
    }

    private func navigateBackToDevicesSelection() {
        router.navigateBack { route in
            if let onboardingRoute = route as? OnboardingRoute,
               case .devicesSelection = onboardingRoute {
                return true
            }
            return false
        }
    }

    private func focusNextStepField() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            switch currentStep {
            case 0: focusedField = .name
            case 1: focusedField = .email
            case 2: focusedField = .password
            default: break
            }
        }
    }
}

#Preview {
    VaultSetupScreen(
        tssType: .KeyImport,
        keyImportInput: .init(mnemonic: "test", chainSettings: [ChainImportSetting(chain: .bitcoin)])
    )
}
