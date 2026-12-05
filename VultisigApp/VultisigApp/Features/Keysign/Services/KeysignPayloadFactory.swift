//
//  KeysignPayloadFactory.swift
//  VultisigApp
//
//  Created by Artur Guseinov on 09.04.2024.
//

import Foundation
import BigInt

struct KeysignPayloadFactory {

    enum Errors: String, Error, LocalizedError {
        case notEnoughBalanceError
        case notEnoughUTXOError
        case utxoTooSmallError
        case utxoSelectionFailedError
        case failToGetAccountNumber
        case failToGetSequenceNo
        case failToGetRecentBlockHash

        var errorDescription: String? {
            return String(NSLocalizedString(rawValue, comment: ""))
        }
    }

    private let utxo = BlockchairService.shared
    private let thor = ThorchainService.shared
    private let sol = SolanaService.shared
    private let sui = SuiService.shared

    func buildTransfer(
        coin: Coin,
        toAddress: String,
        amount: BigInt,
        memo: String?,
        chainSpecific: BlockChainSpecific,
        swapPayload: SwapPayload? = nil,
        approvePayload: ERC20ApprovePayload? = nil,
        vault: Vault,
        wasmExecuteContractPayload: WasmExecuteContractPayload? = nil
    ) async throws -> KeysignPayload {

        var utxos: [UtxoInfo] = []
        // Mutable so Cardano can replace the placeholder `byteFee` with the real
        // size-based fee once UTXOs are selected (see below).
        var resolvedChainSpecific = chainSpecific
        var signData: SignData?

        switch chainSpecific {
        case .UTXO, .Cardano:
            // Use WalletCore transaction planning for UTXO selection (both UTXO and Cardano chains)
            let payload = KeysignPayload(
                coin: coin,
                toAddress: toAddress,
                toAmount: amount,
                chainSpecific: chainSpecific,
                utxos: utxos,
                memo: memo,
                swapPayload: swapPayload,
                approvePayload: approvePayload,
                vaultPubKeyECDSA: vault.pubKeyECDSA,
                vaultLocalPartyID: vault.localPartyID,
                libType: (vault.libType ?? .GG20).toString(),
                wasmExecuteContractPayload: wasmExecuteContractPayload,
                tronTransferContractPayload: nil,
                tronTriggerSmartContractPayload: nil,
                tronTransferAssetContractPayload: nil,
                qbtcClaimPayload: nil,
                isQbtcClaim: false,
                skipBroadcast: false,
                signData: nil
            )

            // Select appropriate UTXO selection method based on chain
            if coin.chain == .cardano {
                utxos = try await selectCardanoUTXOs(keysignPayload: payload)
                // As the initiator, compute the real size-based fee ONCE over the
                // selected UTXOs/outputs and bake it into `byteFee`. This fee is a
                // shared payload constant that every co-signing device forces
                // identically, guaranteeing byte-identical Cardano body bytes (and
                // thus Blake2b sighash parity) across iOS/SDK/Windows/Android. The
                // upstream `fetchSpecific` seeds `byteFee` with a flat placeholder
                // because UTXOs aren't selected yet; we replace it here.
                if case .Cardano(_, let sendMaxAmount, let ttl) = chainSpecific {
                    let feedPayload = makeCardanoFeePayload(
                        coin: coin,
                        toAddress: toAddress,
                        amount: amount,
                        memo: memo,
                        ttl: ttl,
                        sendMaxAmount: sendMaxAmount,
                        utxos: utxos,
                        vault: vault
                    )
                    let dynamicFee = CardanoHelper.estimateDynamicByteFee(keysignPayload: feedPayload)
                    resolvedChainSpecific = .Cardano(byteFee: dynamicFee, sendMaxAmount: sendMaxAmount, ttl: ttl)
                }
            } else {
                utxos = try await selectUTXOs(keysignPayload: payload)
            }

        case .Sui(let referenceGasPrice, let coins, let gasBudget)
            where swapPayload == nil && approvePayload == nil && amount > .zero
            && !SuiCoinType.coversSpendable(
                coins,
                isNativeToken: coin.isNativeToken,
                contractAddress: coin.contractAddress,
                amount: amount,
                gasBudget: gasBudget
            ):
            signData = .signSui(try await suiAddressBalanceTransfer(
                coin: coin,
                toAddress: toAddress,
                amount: amount,
                referenceGasPrice: referenceGasPrice,
                gasBudget: gasBudget
            ))

        default:
            // Non-UTXO chains don't need UTXO selection
            break
        }

        return KeysignPayload(
            coin: coin,
            toAddress: toAddress,
            toAmount: amount,
            chainSpecific: resolvedChainSpecific,
            utxos: utxos,
            memo: memo,
            swapPayload: swapPayload,
            approvePayload: approvePayload,
            vaultPubKeyECDSA: vault.pubKeyECDSA,
            vaultLocalPartyID: vault.localPartyID,
            libType: (vault.libType ?? .GG20).toString(),
            wasmExecuteContractPayload: wasmExecuteContractPayload,
            tronTransferContractPayload: nil,
            tronTriggerSmartContractPayload: nil,
            tronTransferAssetContractPayload: nil,
            qbtcClaimPayload: nil,
            isQbtcClaim: false,
            skipBroadcast: false,
            signData: signData
        )
    }

    /// The address-balance (SIP-58) transaction for a Sui send whose coin
    /// objects cannot fund it, signed at the budget and gas price
    /// `fetchSpecific` priced. Re-reads the balances and fails closed if they
    /// no longer cover the send.
    private func suiAddressBalanceTransfer(
        coin: Coin,
        toAddress: String,
        amount: BigInt,
        referenceGasPrice: BigInt,
        gasBudget: BigInt
    ) async throws -> SignSui {
        let coinType = SuiCoinType.expectedType(isNativeToken: coin.isNativeToken, contractAddress: coin.contractAddress)
        async let ownedCoins = sui.getAllCoins(coin: coin)
        async let context = sui.getAddressBalanceSendContext(address: coin.address, coinType: coinType)
        let resolvedContext = try await context
        let plan = try SuiAddressBalanceTransfer.plan(
            ownedCoins: try await ownedCoins,
            isNativeToken: coin.isNativeToken,
            contractAddress: coin.contractAddress,
            amount: amount,
            gasBudget: gasBudget,
            context: resolvedContext
        )
        let transaction = try SuiAddressBalanceTransfer.transactionData(
            plan: plan,
            sender: coin.address,
            recipient: toAddress,
            amount: amount,
            referenceGasPrice: referenceGasPrice,
            gasBudget: gasBudget,
            context: resolvedContext,
            nonce: .random(in: .min ... .max)
        )
        let unsignedTxMsg = transaction.base64EncodedString()
        do {
            let (computationCost, storageCost) = try await sui.dryRunTransaction(transactionBytes: unsignedTxMsg)
            let requiredBudget = SuiConstants.gasBudget(computationCost: computationCost, storageCost: storageCost)
            guard requiredBudget <= gasBudget else {
                throw HelperError.runtimeError("maxSendPlanChangedError".localized)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SuiService.Errors {
            if case .simulationFailed = error { throw error }
        } catch let error as SuiRPCError {
            throw error
        } catch let error as HelperError {
            throw error
        } catch {
            // Non-execution transport failure: allow signing at the quoted/fallback budget.
        }
        return SignSui(unsignedTxMsg: unsignedTxMsg)
    }

    /// Build a transient payload carrying the selected Cardano UTXOs, used only
    /// to run the initiator's preliminary fee plan (`estimateDynamicByteFee`).
    /// `byteFee` is left at 0 so the planner derives a size-based fee. The memo
    /// must be carried through: a CIP-20 memo grows the signed tx (aux-hash
    /// entry in the body plus the aux CBOR in the envelope), and a fee planned
    /// without it is below the network minimum for the tx that actually gets
    /// signed — the node rejects the broadcast with `FeeTooSmallUTxO`.
    /// Internal (not private) so the fee tests can pin this behavior.
    func makeCardanoFeePayload(
        coin: Coin,
        toAddress: String,
        amount: BigInt,
        memo: String?,
        ttl: UInt64,
        sendMaxAmount: Bool,
        utxos: [UtxoInfo],
        vault: Vault
    ) -> KeysignPayload {
        KeysignPayload(
            coin: coin,
            toAddress: toAddress,
            toAmount: amount,
            chainSpecific: .Cardano(byteFee: 0, sendMaxAmount: sendMaxAmount, ttl: ttl),
            utxos: utxos,
            memo: memo,
            swapPayload: nil,
            approvePayload: nil,
            vaultPubKeyECDSA: vault.pubKeyECDSA,
            vaultLocalPartyID: vault.localPartyID,
            libType: (vault.libType ?? .GG20).toString(),
            wasmExecuteContractPayload: nil,
            tronTransferContractPayload: nil,
            tronTriggerSmartContractPayload: nil,
            tronTransferAssetContractPayload: nil,
            qbtcClaimPayload: nil,
            isQbtcClaim: false,
            skipBroadcast: false,
            signData: nil
        )
    }

    private func selectUTXOs(keysignPayload: KeysignPayload) async throws -> [UtxoInfo] {
        let dustThreshold = keysignPayload.coin.coinType.getFixedDustThreshold()
        let usableUTXOs: [UtxoInfo]

        if keysignPayload.coin.chain == .dash {
            // Dash reads its UTXOs from a node's address index via
            // `getaddressutxos`, which is built from connected blocks —
            // mempool outputs live behind a separate RPC and never appear
            // here. Every entry is confirmed by construction, so the
            // confirmation filter the Blockchair path applies would be dead
            // code; the SDK's Dash client filters on dust alone for the same
            // reason.
            let dashUTXOs = try await DashService.shared.fetchUtxos(
                address: keysignPayload.coin.address
            )
            usableUTXOs = dashUTXOs.filter { $0.amount >= dustThreshold }
        } else {
            // Blockchair path for every other UTXO chain. `SpendableUtxos` is
            // shared with the balance path so the amount offered to planning
            // is exactly the amount the wallet screen showed.
            guard let rows = await utxo.getByKey(key: keysignPayload.coin.blockchairKey)?.utxo else {
                throw Errors.notEnoughUTXOError
            }
            let ownUnconfirmed = try await SpendableUtxos.ownUnconfirmedTxHashes(
                chain: keysignPayload.coin.chain,
                vaultPubKeyECDSA: keysignPayload.vaultPubKeyECDSA
            )
            usableUTXOs = SpendableUtxos.select(
                from: rows,
                dustThreshold: dustThreshold,
                ownUnconfirmedTxHashes: ownUnconfirmed
            )
        }

        if usableUTXOs.isEmpty {
            throw Errors.utxoTooSmallError
        }
        let helper = UTXOChainsHelper.getHelper(coin: keysignPayload.coin)
        guard let utxoHelper = helper else {
            throw Errors.utxoSelectionFailedError
        }
        let tmpKeysignPayload = KeysignPayload(
            coin: keysignPayload.coin,
            toAddress: keysignPayload.toAddress,
            toAmount: keysignPayload.toAmount,
            chainSpecific: keysignPayload.chainSpecific,
            utxos: usableUTXOs,
            memo: keysignPayload.memo,
            swapPayload: keysignPayload.swapPayload,
            approvePayload: keysignPayload.approvePayload,
            vaultPubKeyECDSA: keysignPayload.vaultPubKeyECDSA,
            vaultLocalPartyID: keysignPayload.vaultLocalPartyID,
            libType: keysignPayload.libType,
            wasmExecuteContractPayload: keysignPayload.wasmExecuteContractPayload,
            tronTransferContractPayload: nil,
            tronTriggerSmartContractPayload: nil,
            tronTransferAssetContractPayload: nil,
            qbtcClaimPayload: nil,
            isQbtcClaim: false,
            skipBroadcast: keysignPayload.skipBroadcast,
            signData: nil
        )

        let plan = try utxoHelper.getBitcoinTransactionPlan(keysignPayload: tmpKeysignPayload)
        if plan.utxos.isEmpty {
            // WalletCore records WHY it selected nothing. Surface that verdict
            // instead of the blanket "insufficient UTXOs available", which sends
            // people looking for a consolidation problem when the real cause was
            // a sub-dust remainder or an amount that simply exceeds the balance.
            // Only consulted on an empty selection: a plan that did pick inputs
            // keeps its existing (working) path untouched.
            try UTXOTransactionPlanError.validate(plan)
            throw Errors.notEnoughUTXOError
        }
        return plan.utxos.map { utxo in
            UtxoInfo(
                hash: utxo.outPoint.hash.reversed().toHexString(),
                amount: utxo.amount,
                index: utxo.outPoint.index
            )
        }
    }

    private func selectCardanoUTXOs(keysignPayload: KeysignPayload) async throws -> [UtxoInfo] {
        // Mirror SDK behaviour: ship every available UTXO at the address as
        // an input. WalletCore's Cardano signer picks what it needs at
        // build time. We deliberately don't run `AnySigner.plan(...)` here
        // because its UTXO selection trips `errorLowBalance` on CNT sends —
        // see `Cardano.swift:getCardanoPreSignInputData` for the rationale.
        //
        // The initiator (this code) is the only side that hits Koios; per-UTxO
        // token data crosses the wire via `UtxoInfo.cardanoTokens`. Cosigners
        // read those bytes verbatim — no extra Koios call, no fetch-ordering
        // drift, identical input bytes on both peers by construction.
        let extendedUTXOs = try await CardanoService.shared.getExtendedUTXOs(coin: keysignPayload.coin)

        guard !extendedUTXOs.isEmpty else {
            throw Errors.notEnoughUTXOError
        }

        return extendedUTXOs.map { utxo in
            // Sort tokens canonically so the proto serialises identically
            // regardless of Koios's per-response ordering — keeps the keysign
            // session id stable across retries.
            let sortedAssets = utxo.assets.sorted { lhs, rhs in
                if lhs.policyId != rhs.policyId { return lhs.policyId < rhs.policyId }
                return lhs.assetNameHex < rhs.assetNameHex
            }
            return UtxoInfo(
                hash: utxo.hash,
                amount: Int64(utxo.amount),
                index: utxo.index,
                cardanoTokens: sortedAssets
            )
        }
    }
}
