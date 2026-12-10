//
//  VaultSetupViewModel.swift
//  VultisigApp
//
//  Created by Gaston Mazzeo on 03/12/2025.
//

import Foundation
import Combine
import WalletCore

final class VaultSetupViewModel: ObservableObject, Form {
    @Published var validForm: Bool = false
    private let setupType: KeyImportSetupType
    private let skipsServerVaultCheck: Bool
    private let fastVaultService: FastVaultService

    private(set) lazy var form: [FormField] = {
        // For secure setup, only name is required
        // For fast setup, all fields are required
        if setupType.requiresFastSign {
            return [
                nameField,
                emailField,
                passwordField,
                passwordConfirmField,
                hintField
            ]
        } else {
            return [nameField]
        }
    }()

    @Published var emailField: FormField
    @Published var nameField: FormField
    @Published var passwordField: FormField
    @Published var passwordConfirmField: FormField

    @Published var hintField = FormField(
        placeholder: "enterHint".localized
    )

    @Published var referralField = FormField(
        placeholder: "addFriendsReferral".localized
    )

    var formCancellable: AnyCancellable?

    /// Whether to show FastSign fields (email and password)
    var showFastSignFields: Bool {
        setupType.requiresFastSign
    }

    init(
        setupType: KeyImportSetupType,
        skipsServerVaultCheck: Bool = false,
        fastVaultService: FastVaultService = .shared
    ) {
        self.setupType = setupType
        self.skipsServerVaultCheck = skipsServerVaultCheck
        self.fastVaultService = fastVaultService

        // Always require name field
        self.nameField = FormField(
            label: "vaultName".localized,
            placeholder: "enterVaultName".localized,
            validators: [VaultNameValidator()]
        )

        // For fast setup with FastSign, email and password validators are required
        // For non-FastSign setup, fields are not visible so no validators needed
        if setupType.requiresFastSign {
            self.emailField = FormField(
                label: "email".localized,
                placeholder: "enterYourEmail".localized,
                validators: [EmailValidator()]
            )

            self.passwordField = FormField(
                label: "password".localized,
                placeholder: "enterPassword".localized,
                validators: [RequiredValidator(errorMessage: "passwordIsRequired".localized)]
            )

            self.passwordConfirmField = FormField(
                placeholder: "reEnterPassword".localized,
                validators: [RequiredValidator(errorMessage: "passwordIsRequired".localized)]
            )

            passwordConfirmField.validators.append(ClosureValidator(action: { [weak self] value in
                guard let self else { return }
                if !self.isPasswordConfirmValid(value: value) {
                    throw HelperError.runtimeError("passwordMismatch".localized)
                }
            }))
        } else {
            self.emailField = FormField(
                label: "email".localized,
                placeholder: "enterYourEmail".localized,
                validators: []
            )

            self.passwordField = FormField(
                label: "password".localized,
                placeholder: "enterPassword".localized,
                validators: []
            )

            self.passwordConfirmField = FormField(
                placeholder: "reEnterPassword".localized,
                validators: []
            )
        }
    }

    var vaultName: String {
        nameField.value
    }

    var fastConfig: FastSignConfig {
        FastSignConfig(
            email: emailField.value,
            password: passwordField.value,
            hint: hintField.value.nilIfEmpty,
            isExist: false
        )
    }

    func onLoad() {
        setupForm()
    }

    func setReferralError(_ error: String?) {
        referralField.error = error
        referralField.valid = error == nil
    }

    func clearReferral() {
        referralField.value = ""
        referralField.valid = false
        referralField.error = nil
        referralField.touched = false
    }

    func isPasswordConfirmValid(value: String) -> Bool {
        passwordField.value.isNotEmpty && value == passwordField.value
    }

    /// Whether VultiServer already holds a share for the imported seed, which a
    /// Fast import would overwrite. Only a confirmed share counts: a failed
    /// lookup is indistinguishable from a missing share and must not block.
    func hasServerVault(keyImportInput: KeyImportInput?) async -> Bool {
        guard setupType.requiresFastSign,
              !skipsServerVaultCheck,
              let keyImportInput,
              // The same master key keygen imports, so it becomes `pubKeyECDSA`.
              let masterKey = HDWallet(mnemonic: keyImportInput.mnemonic, passphrase: "")?
                  .getMasterKey(curve: .secp256k1) else {
            return false
        }
        let pubKeyECDSA = masterKey
            .getPublicKeySecp256k1(compressed: true)
            .data.hexString
        return await fastVaultService.presence(pubKeyECDSA: pubKeyECDSA) == .present
    }

    func getVault(keyImportInput: KeyImportInput?) -> Vault {
        let vault = Vault(
            name: vaultName,
            libType: keyImportInput != nil ? .KeyImport : nil,
        )

        if referralField.value.isNotEmpty, referralField.valid {
            vault.referredCode = ReferredCode(code: referralField.value, vault: vault)
        }

        return vault
    }
}
