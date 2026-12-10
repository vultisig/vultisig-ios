//
//  KeysignPayload.swift
//  VultisigApp
//

import Foundation
import BigInt

struct KeysignPayload: Codable, Hashable {
    let coin: Coin
    let toAddress: String
    let toAmount: BigInt
    let chainSpecific: BlockChainSpecific
    let utxos: [UtxoInfo]
    let memo: String?
    let swapPayload: SwapPayload?
    let approvePayload: ERC20ApprovePayload?
    let vaultPubKeyECDSA: String
    let vaultLocalPartyID: String
    let libType: String
    let wasmExecuteContractPayload: WasmExecuteContractPayload?
    let tronTransferContractPayload: TronTransferContractPayload?
    let tronTriggerSmartContractPayload: TronTriggerSmartContractPayload?
    let tronTransferAssetContractPayload: TronTransferAssetContractPayload?
    /// Set on the initiating device when constructing a QBTC claim. Local-only:
    /// not round-tripped through the proto `KeysignPayload`. See
    /// `QBTCClaimPayload` for rationale.
    let qbtcClaimPayload: QBTCClaimPayload?
    /// Marker round-tripped through the proto: signals to the peer device
    /// that the BTC ECDSA signature it's about to produce is for a QBTC
    /// claim. The peer derives the claimer's QBTC address from its own
    /// vault (same SecureVault → same QBTC coin → same derived address)
    /// and computes the message hash locally, refusing to blind-sign
    /// whatever the initiator asks for.
    let isQbtcClaim: Bool
    /// Set on the initiating device when constructing a Solana native-staking
    /// delegate. Local-only: not round-tripped through the proto `KeysignPayload`
    /// (signing rides the wallet-core signing-input bytes relayed via
    /// `signData = .signSolana`, not a relay field). The initiator reads it to
    /// build the unsigned transaction once; peer devices see nil and sign the
    /// relayed raw bytes. See `SolanaStakingSignDataResolver`.
    let solanaStakingPayload: SolanaStakingPayload?
    /// Set on the initiating device when `signData` carries a Kamino vault
    /// transaction this app built, validated and simulated. Local-only, and read
    /// by exactly one thing: the pre-keysign blockhash refresh, which may only
    /// splice a fresh blockhash into raw Solana bytes it knows are ours. See
    /// `KaminoKeysignPayload`.
    let kaminoPayload: KaminoKeysignPayload?
    let skipBroadcast: Bool
    let signData: SignData?
    let dappMetadata: DAppMetadata?

    /// Memberwise init with `dappMetadata` defaulting to `nil` so existing
    /// construction sites don't need to opt into the new field. The proto
    /// mapping is the only producer of non-nil dApp metadata today.
    init(
        coin: Coin,
        toAddress: String,
        toAmount: BigInt,
        chainSpecific: BlockChainSpecific,
        utxos: [UtxoInfo],
        memo: String?,
        swapPayload: SwapPayload?,
        approvePayload: ERC20ApprovePayload?,
        vaultPubKeyECDSA: String,
        vaultLocalPartyID: String,
        libType: String,
        wasmExecuteContractPayload: WasmExecuteContractPayload?,
        tronTransferContractPayload: TronTransferContractPayload?,
        tronTriggerSmartContractPayload: TronTriggerSmartContractPayload?,
        tronTransferAssetContractPayload: TronTransferAssetContractPayload?,
        qbtcClaimPayload: QBTCClaimPayload?,
        isQbtcClaim: Bool,
        solanaStakingPayload: SolanaStakingPayload? = nil,
        kaminoPayload: KaminoKeysignPayload? = nil,
        skipBroadcast: Bool,
        signData: SignData?,
        dappMetadata: DAppMetadata? = nil
    ) {
        self.coin = coin
        self.toAddress = toAddress
        self.toAmount = toAmount
        self.chainSpecific = chainSpecific
        self.utxos = utxos
        self.memo = memo
        self.swapPayload = swapPayload
        self.approvePayload = approvePayload
        self.vaultPubKeyECDSA = vaultPubKeyECDSA
        self.vaultLocalPartyID = vaultLocalPartyID
        self.libType = libType
        self.wasmExecuteContractPayload = wasmExecuteContractPayload
        self.tronTransferContractPayload = tronTransferContractPayload
        self.tronTriggerSmartContractPayload = tronTriggerSmartContractPayload
        self.tronTransferAssetContractPayload = tronTransferAssetContractPayload
        self.qbtcClaimPayload = qbtcClaimPayload
        self.isQbtcClaim = isQbtcClaim
        self.solanaStakingPayload = solanaStakingPayload
        self.kaminoPayload = kaminoPayload
        self.skipBroadcast = skipBroadcast
        self.signData = signData
        self.dappMetadata = dappMetadata
    }

    /// Returns a copy of the payload with `signData` swapped. Used by the
    /// Cosmos staking branch in Verify-time keysign-payload assembly so a
    /// payload built without a SignDoc (the default `buildTransfer` shape)
    /// can be re-emitted carrying the proto-encoded staking msg without
    /// duplicating the 18-field memberwise init at every call site.
    func withSignData(_ signData: SignData) -> KeysignPayload {
        KeysignPayload(
            coin: coin,
            toAddress: toAddress,
            toAmount: toAmount,
            chainSpecific: chainSpecific,
            utxos: utxos,
            memo: memo,
            swapPayload: swapPayload,
            approvePayload: approvePayload,
            vaultPubKeyECDSA: vaultPubKeyECDSA,
            vaultLocalPartyID: vaultLocalPartyID,
            libType: libType,
            wasmExecuteContractPayload: wasmExecuteContractPayload,
            tronTransferContractPayload: tronTransferContractPayload,
            tronTriggerSmartContractPayload: tronTriggerSmartContractPayload,
            tronTransferAssetContractPayload: tronTransferAssetContractPayload,
            qbtcClaimPayload: qbtcClaimPayload,
            isQbtcClaim: isQbtcClaim,
            solanaStakingPayload: solanaStakingPayload,
            kaminoPayload: kaminoPayload,
            skipBroadcast: skipBroadcast,
            signData: signData,
            dappMetadata: dappMetadata
        )
    }

    /// Returns a copy of the payload carrying the local-only Solana staking
    /// intent. Used by the Verify → KeysignPayload bridge so the
    /// transfer-shaped base payload from the keysign factory can be re-emitted
    /// with the delegate payload (which drives the unsigned-tx build) without
    /// duplicating the memberwise init at the call site.
    func withSolanaStakingPayload(_ payload: SolanaStakingPayload) -> KeysignPayload {
        KeysignPayload(
            coin: coin,
            toAddress: toAddress,
            toAmount: toAmount,
            chainSpecific: chainSpecific,
            utxos: utxos,
            memo: memo,
            swapPayload: swapPayload,
            approvePayload: approvePayload,
            vaultPubKeyECDSA: vaultPubKeyECDSA,
            vaultLocalPartyID: vaultLocalPartyID,
            libType: libType,
            wasmExecuteContractPayload: wasmExecuteContractPayload,
            tronTransferContractPayload: tronTransferContractPayload,
            tronTriggerSmartContractPayload: tronTriggerSmartContractPayload,
            tronTransferAssetContractPayload: tronTransferAssetContractPayload,
            qbtcClaimPayload: qbtcClaimPayload,
            isQbtcClaim: isQbtcClaim,
            solanaStakingPayload: payload,
            kaminoPayload: kaminoPayload,
            skipBroadcast: skipBroadcast,
            signData: signData,
            dappMetadata: dappMetadata
        )
    }

    /// Returns a copy of the payload with `chainSpecific` swapped. Used by the
    /// co-signer to re-stamp the live ZEC consensus branch id onto a payload
    /// rebuilt from proto (the proto can't carry it) before computing sighashes.
    func withChainSpecific(_ chainSpecific: BlockChainSpecific) -> KeysignPayload {
        KeysignPayload(
            coin: coin,
            toAddress: toAddress,
            toAmount: toAmount,
            chainSpecific: chainSpecific,
            utxos: utxos,
            memo: memo,
            swapPayload: swapPayload,
            approvePayload: approvePayload,
            vaultPubKeyECDSA: vaultPubKeyECDSA,
            vaultLocalPartyID: vaultLocalPartyID,
            libType: libType,
            wasmExecuteContractPayload: wasmExecuteContractPayload,
            tronTransferContractPayload: tronTransferContractPayload,
            tronTriggerSmartContractPayload: tronTriggerSmartContractPayload,
            tronTransferAssetContractPayload: tronTransferAssetContractPayload,
            qbtcClaimPayload: qbtcClaimPayload,
            isQbtcClaim: isQbtcClaim,
            solanaStakingPayload: solanaStakingPayload,
            kaminoPayload: kaminoPayload,
            skipBroadcast: skipBroadcast,
            signData: signData,
            dappMetadata: dappMetadata
        )
    }

    /// The address a swap ultimately delivers to, but only when the user
    /// directed the output somewhere other than their own address on the
    /// destination chain (the advanced-settings "external recipient"). `nil`
    /// for the common case where funds return to the user's own address — there
    /// is nothing meaningful to surface — and for swaps whose real output
    /// target can't be recovered from the peer-visible payload.
    ///
    /// A swap confirmation must derive the destination here rather than show
    /// `toAddress`: for a swap `toAddress` is the provider's router / inbound
    /// contract, never a user-facing destination.
    var swapExternalRecipient: String? {
        guard let swapPayload else { return nil }

        // THORChain / Maya bake the destination into the swap memo's DESTADDR
        // field — the only provider family whose real output target is
        // recoverable from the peer-visible payload today. Generic (1inch /
        // Kyber / LiFi / Jupiter) bury it in opaque router calldata and never
        // honor an external recipient; SwapKit's lives inside `txPayload`.
        switch swapPayload {
        case .thorchain, .thorchainChainnet, .thorchainStagenet, .mayachain:
            break
        case .generic, .swapkit:
            return nil
        }

        guard let memo,
              let destination = SwapRecipientVerifier.memoDestination(from: memo),
              !SwapRecipientVerifier.addressesMatch(destination, swapPayload.toCoin.address) else {
            return nil
        }
        return destination
    }

    var signAmino: SignAmino? {
        guard case let .signAmino(amino) = signData else {
            return nil
        }
        return amino
    }

    var signDirect: SignDirect? {
        guard case let .signDirect(direct) = signData else {
            return nil
        }
        return direct
    }

    var signSolana: SignSolana? {
        guard case let .signSolana(solana) = signData else {
            return nil
        }
        return solana
    }

    var signBitcoin: SignBitcoin? {
        guard case let .signBitcoin(bitcoin) = signData else {
            return nil
        }
        return bitcoin
    }

    var signTon: SignTon? {
        guard case let .signTon(ton) = signData else {
            return nil
        }
        return ton
    }

    var signSui: SignSui? {
        guard case let .signSui(sui) = signData else {
            return nil
        }
        return sui
    }

    var signRipple: SignRipple? {
        guard case let .signRipple(ripple) = signData else {
            return nil
        }
        return ripple
    }

    var fromAmountString: String {
        let decimalAmount = Decimal(string: swapPayload?.fromAmount.description ?? "") ?? Decimal.zero
        let power = Decimal(sign: .plus, exponent: -(swapPayload?.fromCoin.decimals ?? 1), significand: 1)
        return "\((decimalAmount * power).formatForDisplay()) \(swapPayload?.fromCoin.ticker ?? "")"
    }

    var fromAmountFiatString: String {
        let newValueFiat = (Decimal(string: swapPayload?.fromAmount.description ?? "") ?? Decimal.zero) * Decimal(swapPayload?.fromCoin.price ?? 1)
        let truncatedValueFiat = newValueFiat.truncated(toPlaces: 2)
        let power = Decimal(sign: .plus, exponent: -(swapPayload?.fromCoin.decimals ?? 1), significand: 1)
        return NSDecimalNumber(decimal: truncatedValueFiat * power).stringValue
    }

    var toAmountWithTickerString: String {
        return "\(toAmountString) \(coin.ticker)"
    }

    var toAmountDecimal: Decimal {
        let decimalAmount = Decimal(string: toAmount.description) ?? Decimal.zero
        let power = Decimal(sign: .plus, exponent: -coin.decimals, significand: 1)
        return decimalAmount * power
    }

    var toAmountString: String {
        return toAmountDecimal.formatForDisplay()
    }

    var toSwapAmountFiatString: String {
        swapPayload?.toCoin.fiat(decimal: swapPayload?.toAmountDecimal ?? 0).description ?? ""
    }

    var toSendAmountFiatString: String {
        return coin.fiat(decimal: toAmountDecimal).description
    }

    /// Returns the fee carried by the signData (in base units) for Cosmos-based
    /// chains: `signAmino.fee.amount`, or the fee inside
    /// `signDirect.authInfoBytes` (native staking, QBTC, dApp requests). Returns
    /// `nil` when there is no signData, it has no native-denom fee, or the chain
    /// isn't Cosmos-rooted, letting callers fall back to the estimated
    /// `blockChainSpecific` fee.
    ///
    /// Fixes: Rujira CosmWasm calls declare `fee.amount = 0` but the estimate shows
    /// a non-zero fallback (e.g. 0.02 RUNE). Parity with Windows PR #3843.
    func dappSuppliedCosmosFee() -> UInt64? {
        guard coin.chainType == .Cosmos || coin.chainType == .THORChain else {
            return nil
        }

        let nativeDenom = coin.chain.feeUnit.lowercased()

        if let amino = signAmino {
            guard let supplied = Self.sumFee(amino.fee.amount.map { ($0.denom, $0.amount) }, denom: nativeDenom) else {
                return nil
            }
            // Apply the same floor the signing path uses (see
            // CosmosSignDataBuilder.getFee), so the displayed dApp fee can
            // never fall below the live network minimum and stays equal to
            // the signed fee. Non-floored chains return `supplied` verbatim.
            return CosmosFeeFloorConfig.flooredFee(
                for: coin.chain,
                computedFee: supplied,
                gasLimit: UInt64(amino.fee.gas) ?? 0
            )
        }

        // signDirect bytes are signed verbatim, so no floor: show what they say.
        if let direct = signDirect,
           let authInfo = Data(base64Encoded: direct.authInfoBytes),
           let fee = CosmosSignDirectParser.extractFee(from: authInfo) {
            return Self.sumFee(fee.amounts, denom: nativeDenom)
        }

        return nil
    }

    /// Sum of the fee coins in `denom`, or `nil` when there are none. Checked:
    /// untrusted amounts could overflow UInt64 and trap, so that is `nil` too.
    private static func sumFee(_ coins: [(denom: String, amount: String)], denom: String) -> UInt64? {
        let amounts = coins.filter { $0.denom.lowercased() == denom }.compactMap { UInt64($0.amount) }
        guard !amounts.isEmpty else { return nil }
        var total: UInt64 = 0
        for value in amounts {
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    static let example = KeysignPayload(
        coin: Coin.example,
        toAddress: "toAddress",
        toAmount: 100,
        chainSpecific: BlockChainSpecific.UTXO(byteFee: 100, sendMaxAmount: false),
        utxos: [],
        memo: "Memo",
        swapPayload: nil,
        approvePayload: nil,
        vaultPubKeyECDSA: "12345",
        vaultLocalPartyID: "iPhone-100",
        libType: LibType.DKLS.toString(),
        wasmExecuteContractPayload: nil,
        tronTransferContractPayload: nil,
        tronTriggerSmartContractPayload: nil,
        tronTransferAssetContractPayload: nil,
        qbtcClaimPayload: nil,
        isQbtcClaim: false,
        solanaStakingPayload: nil,
        skipBroadcast: false,
        signData: nil,
        dappMetadata: nil
    )
}
