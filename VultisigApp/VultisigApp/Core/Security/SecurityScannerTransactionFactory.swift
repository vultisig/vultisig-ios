//
//  SecurityScannerTransactionFactory.swift
//  VultisigApp
//
//  Created by Gaston Mazzeo on 29/07/2025.
//

import WalletCore
import BigInt

enum SecurityScannerTransactionFactoryError: Error {
    case notSupported(chain: Chain)
    case swapProviderNotSupported
    case invalidAddress(String)
    case invalidBlockchainSpecific(String)
}

struct SecurityScannerTransactionFactory: SecurityScannerTransactionFactoryProtocol {
    func createSecurityScanner(transaction: SendTransaction, vault: Vault) async throws -> SecurityScannerTransaction {
        let chain = transaction.coin.chain
        switch chain.chainType {
        case .EVM:
            return try createEVMSecurityScanner(transaction: transaction)
        case .Solana:
            return try await createSOLSecurityScanner(transaction: transaction)
        case .Sui:
            return try await createSUISecurityScanner(transaction: transaction, vault: vault)
        case .UTXO:
            return try await createBTCSecurityScanner(transaction: transaction, vault: vault)
        default:
            throw SecurityScannerTransactionFactoryError.notSupported(chain: chain)
        }
    }

    func createSecurityScanner(transaction: SwapTransaction) throws -> SecurityScannerTransaction {
        let chain = transaction.fromCoin.chain
        switch chain.chainType {
        case .EVM:
            return try createEVMSecurityScanner(transaction: transaction)
        case .Solana:
            return try createSOLSecurityScanner(transaction: transaction)
        default:
            throw SecurityScannerTransactionFactoryError.notSupported(chain: chain)
        }
    }

    /// Build a scan that screens the swap's external recipient on the
    /// DESTINATION chain (not the source-chain swap tx). Modelled as a native
    /// transfer to the recipient so Blockaid flags a malicious/sanctioned
    /// destination address. Only EVM destinations are modelled here — they are a
    /// clean address-shaped scan; other chains rely on the provider's own
    /// address screening (SwapKit AML; THOR/Maya require user-controlled
    /// destinations). Throws `notSupported` when the destination chain can't be
    /// screened this way so the caller can skip gracefully.
    func createRecipientSecurityScanner(transaction: SwapTransaction) throws -> SecurityScannerTransaction {
        let toCoin = transaction.toCoin
        let chain = toCoin.chain
        guard chain.chainType == .EVM else {
            throw SecurityScannerTransactionFactoryError.notSupported(chain: chain)
        }
        return SecurityScannerTransaction(
            chain: chain,
            type: SecurityTransactionType.coinTransfer,
            from: toCoin.address,
            to: transaction.recipientAddress,
            amount: BigInt.zero,
            data: "0x"
        )
    }
}

// MARK: - Send Transactions

private extension SecurityScannerTransactionFactory {
    func createEVMSecurityScanner(transaction: SendTransaction) throws -> SecurityScannerTransaction {
        let transferType: SecurityTransactionType
        let amount: BigInt
        let data: String
        let to: String

        if !transaction.coin.isNativeToken {
            let tokenAmount = transaction.amountInRaw
            transferType = SecurityTransactionType.tokenTransfer
            amount = BigInt.zero
            data = try EthereumFunction.transferErc20Encoder(address: transaction.toAddress, amount: tokenAmount)
            to = transaction.coin.contractAddress
        } else {
            transferType = SecurityTransactionType.coinTransfer
            amount = transaction.amountInRaw
            data = "0x"
            to = transaction.toAddress
        }

        return SecurityScannerTransaction(
            chain: transaction.coin.chain,
            type: transferType,
            from: transaction.fromAddress,
            to: to,
            amount: amount,
            data: data
        )
    }

    func createSOLSecurityScanner(transaction: SendTransaction) async throws -> SecurityScannerTransaction {
        guard Base58.decodeNoCheck(string: transaction.fromAddress) != nil else {
            throw SecurityScannerTransactionFactoryError.invalidAddress(transaction.fromAddress)
        }
        var blockchainSpecific: BlockChainSpecific = try await BlockChainService.shared.fetchSpecific(tx: transaction)
        let type: SecurityTransactionType

        if transaction.coin.isNativeToken {
            type = .coinTransfer
        } else {
            type = .tokenTransfer
            guard case let .Solana(recentBlockHash, priorityFee, priorityLimit, fromAddressPubKey, toAddressPubKey, hasProgramId) = blockchainSpecific else {
                throw SecurityScannerTransactionFactoryError.invalidBlockchainSpecific("Expected Solana specific data")
            }
            blockchainSpecific = BlockChainSpecific.Solana(
                recentBlockHash: recentBlockHash,
                priorityFee: priorityFee,
                priorityLimit: priorityLimit,
                fromAddressPubKey: fromAddressPubKey,
                toAddressPubKey: toAddressPubKey,
                hasProgramId: hasProgramId
            )
        }

        let keysignPayload = KeysignPayload(
            coin: transaction.coin,
            toAddress: transaction.toAddress,
            toAmount: transaction.amountInRaw,
            chainSpecific: blockchainSpecific,
            utxos: [],
            memo: transaction.memo,
            swapPayload: nil,
            approvePayload: nil,
            vaultPubKeyECDSA: "", // no need for SOL prehash
            vaultLocalPartyID: "", // no need for SOL prehash
            libType: .empty, // no need for SOL prehash
            wasmExecuteContractPayload: nil,
            tronTransferContractPayload: nil,
            tronTriggerSmartContractPayload: nil,
            tronTransferAssetContractPayload: nil,
            qbtcClaimPayload: nil,
            isQbtcClaim: false,
            skipBroadcast: false,
            signData: nil
        )

        let transactionZeroX = try SolanaHelper.getZeroSignedTransaction(keysignPayload: keysignPayload)

        return SecurityScannerTransaction(
            chain: transaction.coin.chain,
            type: type,
            from: transaction.fromAddress,
            to: transaction.toAddress,
            amount: BigInt.zero, // encoded in tx
            data: transactionZeroX
        )
    }

    func createSUISecurityScanner(transaction: SendTransaction, vault: Vault) async throws -> SecurityScannerTransaction {
        var specific = try await BlockChainService.shared.fetchSpecific(tx: transaction)
        guard case let .Sui(referenceGasPrice, specificCoins, gasBudget) = specific else {
            throw HelperError.runtimeError("Error Blockchain Specific is not SUI")
        }

        // Preserve empty `specificCoins` on positive sends: BlockChainService leaves it
        // empty to signal the SIP-58 address-balance PTB path (`signSui`). Re-fetching
        // owned coins here would make Blockaid scan a legacy `PaySui` tx while Sign signs `signSui`.
        if specificCoins.isEmpty && transaction.amountInRaw <= .zero {
            let coins = try await SuiService.shared.getAllCoins(coin: transaction.coin)
            specific = BlockChainSpecific.Sui(
                referenceGasPrice: referenceGasPrice,
                coins: coins,
                gasBudget: gasBudget
            )
        }

        let keySignPayload = try await KeysignPayloadFactory().buildTransfer(
            coin: transaction.coin,
            toAddress: transaction.toAddress,
            amount: transaction.amountInRaw,
            memo: transaction.memo,
            chainSpecific: specific,
            vault: vault
        )
        let serializedTransaction = try SuiHelper.getZeroSignedTransaction(keysignPayload: keySignPayload)

        return SecurityScannerTransaction(
            chain: transaction.coin.chain,
            type: SecurityTransactionType.coinTransfer,
            from: transaction.fromAddress,
            to: transaction.toAddress,
            amount: BigInt.zero,
            data: serializedTransaction
        )
    }

    func createBTCSecurityScanner(transaction: SendTransaction, vault: Vault) async throws -> SecurityScannerTransaction {
        let specific = try await BlockChainService.shared.fetchSpecific(tx: transaction)
        let keySignPayload = try await KeysignPayloadFactory().buildTransfer(
            coin: transaction.coin,
            toAddress: transaction.toAddress,
            amount: transaction.amountInRaw,
            memo: transaction.memo,
            chainSpecific: specific,
            vault: vault
        )

        let inputData = try UTXOChainsHelper(coin: .bitcoin).getUnsignedTransactionHex(keysignPayload: keySignPayload)

        return SecurityScannerTransaction(
            chain: transaction.coin.chain,
            type: SecurityTransactionType.coinTransfer,
            from: transaction.fromAddress,
            to: transaction.toAddress,
            amount: transaction.amountInRaw,
            data: inputData
        )
    }
}

// MARK: - Swap Transactions

private extension SecurityScannerTransactionFactory {
    func createSOLSecurityScanner(transaction: SwapTransaction) throws -> SecurityScannerTransaction {
        guard let decodedAddress = Base58.decodeNoCheck(string: transaction.fromCoin.address),
              decodedAddress.count == 32 else {
            throw SecurityScannerTransactionFactoryError.invalidAddress(transaction.fromCoin.address)
        }
        guard let quote = transaction.quote else {
            throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
        }

        let base64Transaction: String
        switch quote {
        case .lifi(let quote, _, _), .jupiter(let quote, _, _, _):
            base64Transaction = quote.tx.data
        case .swapkit(let response, _, _):
            guard case let .solana(base64) = response.tx else {
                throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
            }
            base64Transaction = base64
        case .mayachain, .thorchain, .thorchainChainnet, .thorchainStagenet,
                .oneinch, .kyberswap:
            throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
        }

        guard let transactionData = Data(base64Encoded: base64Transaction),
              !transactionData.isEmpty else {
            throw SecurityScannerTransactionFactoryError.invalidBlockchainSpecific(
                "Expected a base64 Solana swap transaction"
            )
        }

        // Aggregators and the signer use base64 for the same wire transaction;
        // Blockaid's Solana request contract requires those bytes as base58.
        return SecurityScannerTransaction(
            chain: transaction.fromCoin.chain,
            type: .swap,
            from: transaction.fromCoin.address,
            to: transaction.recipientAddress,
            amount: .zero,
            data: Base58.encodeNoCheck(data: transactionData)
        )
    }

    func createEVMSecurityScanner(transaction: SwapTransaction) throws -> SecurityScannerTransaction {
        // Limit-swap orders are deposits with a memo; the EVM scanner
        // path only handles the routed-swap providers below.
        guard let quote = transaction.quote else {
            throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
        }
        switch quote {
        case .oneinch(let quote, _), .lifi(let quote, _, _):
            return try buildSwapSecurityScannerTransaction(
                srcToken: transaction.fromCoin,
                from: quote.tx.from,
                to: quote.tx.to,
                amount: quote.tx.value,
                data: quote.tx.data,
                precedingTransactions: try approveScanTransactions(transaction: transaction)
            )
        case .kyberswap(let quote, _):
            return try buildSwapSecurityScannerTransaction(
                srcToken: transaction.fromCoin,
                from: quote.tx.from,
                to: quote.tx.to,
                amount: quote.tx.value,
                data: quote.tx.data,
                precedingTransactions: try approveScanTransactions(transaction: transaction)
            )
        case .swapkit(let response, _, _):
            guard case let .evm(tx) = response.tx else {
                throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
            }
            return try buildSwapSecurityScannerTransaction(
                srcToken: transaction.fromCoin,
                from: tx.from,
                to: tx.to,
                amount: tx.value,
                data: tx.data,
                precedingTransactions: try approveScanTransactions(transaction: transaction)
            )
        case .mayachain, .thorchain, .thorchainChainnet, .thorchainStagenet, .jupiter:
            // Jupiter is Solana-only; this EVM scanner is never reached for it
            // (the source-chain guard routes Solana swaps away), but the switch
            // must stay exhaustive.
            throw SecurityScannerTransactionFactoryError.swapProviderNotSupported
        }
    }

    func buildSwapSecurityScannerTransaction(
        srcToken: Coin,
        from: String,
        to: String,
        amount: String,
        data: String,
        precedingTransactions: [SecurityScannerTransaction]
    ) throws -> SecurityScannerTransaction {
        SecurityScannerTransaction(
            chain: srcToken.chain,
            type: SecurityTransactionType.swap,
            from: from,
            to: to,
            amount: BigInt(amount) ?? .zero,
            data: data,
            precedingTransactions: precedingTransactions
        )
    }

    /// The approve legs the swap signs ahead of itself, taken from the approval
    /// decision the swap is signed with. Without them the swap reverts in
    /// simulation for lack of allowance.
    func approveScanTransactions(transaction: SwapTransaction) throws -> [SecurityScannerTransaction] {
        guard let decision = transaction.approvalDecision else {
            return []
        }
        let query = decision.query
        guard let payload = decision.requirement.approvePayload(amount: query.amount, spender: query.spender) else {
            return []
        }
        return try payload.legAmounts.map { amount in
            SecurityScannerTransaction(
                chain: query.chain,
                type: SecurityTransactionType.approval,
                from: query.owner,
                to: query.token,
                amount: .zero,
                data: try EthereumFunction.approvalErc20Encoder(address: payload.spender, amount: amount)
            )
        }
    }
}
