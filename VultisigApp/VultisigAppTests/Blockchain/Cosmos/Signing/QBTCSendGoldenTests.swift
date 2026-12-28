//
//  QBTCSendGoldenTests.swift
//  VultisigAppTests
//
//  Golden-vector pin for QBTC's plain MsgSend path (`transactionType` 0 /
//  `.unspecified`, the default). `QBTCHelper` signs with ML-DSA
//  (`DilithiumKeysignResponse`), not the `TssKeysignResponse` the
//  `SigningGolden*` harness's vectors are typed on, so a plain send is pinned
//  here instead of in `SigningGoldenMatrix`. `QBTCSignDirectCosignByteEqualityTests`
//  already pins the vote/signDirect path against real Windows/SDK vectors;
//  this fills the matching gap for an ordinary send, self-signed
//  deterministically. `testSendMatchesSDKCrossEncoderGolden` separately pins
//  the SDK's cross-encoder MsgSend vector (ML-DSA-65 type URL, sign mode 1000).
//  The send vectors were regenerated with cosmjs (see
//  `fixtures/qbtc-voteweighted/README.md`) when QBTC moved to ML-DSA-65.
//

@testable import VultisigApp
import XCTest

final class QBTCSendGoldenTests: XCTestCase {

    private static let fromAddress = "qbtc1lm0mwvt8pknymlrat3z2slrpz0un45ghp1cx1s"
    private static let toAddress = "qbtc13vp28kmfx3kznmukw20ev8gfk8tyyt42gcqayz"
    private static let hexPublicKey = "3a2f1e0d9c8b7a6958473625140f0e0d0c0b0a090807060504030201000102"
    // Not a real ML-DSA signature — QBTCHelper.getSignedTransaction embeds it
    // in TxRaw verbatim without verifying it, so any fixed hex pins the golden.
    private static let fakeSignatureHex = String(repeating: "ab", count: 64)

    private static func makeCoin() -> Coin {
        let meta = CoinMeta(
            chain: .qbtc, ticker: "QBTC", logo: "qbtc", decimals: 8,
            priceProviderId: "", contractAddress: "", isNativeToken: true
        )
        return Coin(asset: meta, address: fromAddress, hexPublicKey: hexPublicKey)
    }

    private static func makeSendPayload(gas: UInt64 = 5_000, gasLimit: UInt64? = nil) -> KeysignPayload {
        KeysignPayload(
            coin: makeCoin(),
            toAddress: toAddress,
            toAmount: 100_000_000,
            chainSpecific: .Cosmos(accountNumber: 12_345, sequence: 2, gas: gas, transactionType: 0, ibcDenomTrace: nil, gasLimit: gasLimit),
            utxos: [],
            memo: nil,
            swapPayload: nil,
            approvePayload: nil,
            vaultPubKeyECDSA: "",
            vaultLocalPartyID: "iPhone-test",
            libType: LibType.DKLS.toString(),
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

    func testSendPreSignedImageHash() throws {
        let hashes = try QBTCHelper.create().getPreSignedImageHash(keysignPayload: Self.makeSendPayload())
        XCTAssertEqual(hashes, ["4497cde26d89de7d50c213a4b988ca9b6f843327afbaf1636549010db1636f2b"])
    }

    func testSendSignedTransactionTxRaw() throws {
        let payload = Self.makeSendPayload()
        let hashes = try QBTCHelper.create().getPreSignedImageHash(keysignPayload: payload)
        guard hashes.count == 1, let hash = hashes.first else {
            XCTFail("Expected exactly one QBTC pre-sign hash")
            return
        }
        let signatures: [String: DilithiumKeysignResponse] = [
            hash: DilithiumKeysignResponse(msg: hash, signature: Self.fakeSignatureHex)
        ]
        let result = try QBTCHelper.create().getSignedTransaction(keysignPayload: payload, signatures: signatures)
        XCTAssertEqual(result.transactionHash, "0B4BDDBEAC3AE7C760399EA453D91787CA0025B338641E5C85AD7897F4D25789")
        XCTAssertEqual(
            result.rawTransaction,
            "{\"tx_bytes\":\"CpABCo0BChwvY29zbW9zLmJhbmsudjFiZXRhMS5Nc2dTZW5kEm0KK3FidGMxbG0wbXd2dDhwa255bWxyYXQzejJzbHJwejB1bjQ1Z2hwMWN4MXMSK3FidGMxM3ZwMjhrbWZ4M2t6bm11a3cyMGV2OGdmazh0eXl0NDJnY3FheXoaEQoEcWJ0YxIJMTAwMDAwMDAwEmMKTQpCCh0vY29zbW9zLmNyeXB0by5tbGRzYTY1LlB1YktleRIhCh86Lx4NnIt6aVhHNiUUDw4NDAsKCQgHBgUEAwIBAAECEgUKAwjoBxgCEhIKDAoEcWJ0YxIENTAwMBDgpxIaQKurq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6s=\",\"mode\":\"BROADCAST_MODE_SYNC\"}"
        )
    }

    // MARK: - SDK cross-encoder golden

    /// `testdata/cross-encoder-golden/qbtc-msgsend.json` in vultisig-sdk: a
    /// MsgSend SignDoc pinned by two independent SDK encoders. Matching it here
    /// proves iOS encodes the ML-DSA-65 type URL and sign mode 1000 exactly as
    /// desktop and the SDK do, so a Secure Vault co-signs the same hash.
    private enum SDKMsgSendGolden {
        static let sender = "qbtc1sender0000000000000000000000000000000"
        static let recipient = "qbtc1receiver000000000000000000000000000000"
        static let pubKeyHex = String(repeating: "aa", count: 32)
        static let signatureHex = String(repeating: "55", count: 64)
        static let signDocSHA256Hex = "d28c2d04c2842a4232dab9d88be5c70b9fbf33a9130ef5ac1d849c4dd956ea0a"
        static let serialized = "{\"tx_bytes\":\"Cp4BCokBChwvY29zbW9zLmJhbmsudjFiZXRhMS5Nc2dTZW5kEmkKKnFidGMxc2VuZGVyMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMBIrcWJ0YzFyZWNlaXZlcjAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMBoOCgRxYnRjEgYxMjM0NTYSEGNvbXBpbGVUeCBnb2xkZW4SZApOCkMKHS9jb3Ntb3MuY3J5cHRvLm1sZHNhNjUuUHViS2V5EiIKIKqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqEgUKAwjoBxgDEhIKDAoEcWJ0YxIEMjUwMBDgpxIaQFVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVVU=\",\"mode\":\"BROADCAST_MODE_SYNC\"}"

        static func payload() -> KeysignPayload {
            let meta = CoinMeta(
                chain: .qbtc, ticker: "QBTC", logo: "qbtc", decimals: 8,
                priceProviderId: "", contractAddress: "", isNativeToken: true
            )
            return KeysignPayload(
                coin: Coin(asset: meta, address: sender, hexPublicKey: pubKeyHex),
                toAddress: recipient,
                toAmount: 123_456,
                chainSpecific: .Cosmos(accountNumber: 7, sequence: 3, gas: 2_500, transactionType: 0, ibcDenomTrace: nil, gasLimit: nil),
                utxos: [],
                memo: "compileTx golden",
                swapPayload: nil,
                approvePayload: nil,
                vaultPubKeyECDSA: "",
                vaultLocalPartyID: "iPhone-test",
                libType: LibType.DKLS.toString(),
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
    }

    func testSendMatchesSDKCrossEncoderGolden() throws {
        let payload = SDKMsgSendGolden.payload()
        let hashes = try QBTCHelper.create().getPreSignedImageHash(keysignPayload: payload)
        XCTAssertEqual(hashes, [SDKMsgSendGolden.signDocSHA256Hex])

        let signatures: [String: DilithiumKeysignResponse] = [
            SDKMsgSendGolden.signDocSHA256Hex: DilithiumKeysignResponse(
                msg: SDKMsgSendGolden.signDocSHA256Hex,
                signature: SDKMsgSendGolden.signatureHex
            )
        ]
        let result = try QBTCHelper.create().getSignedTransaction(keysignPayload: payload, signatures: signatures)
        XCTAssertEqual(result.rawTransaction, SDKMsgSendGolden.serialized)
    }

    func testSendPreSignedImageHashIsDeterministic() throws {
        let payload = Self.makeSendPayload()
        let first = try QBTCHelper.create().getPreSignedImageHash(keysignPayload: payload)
        let second = try QBTCHelper.create().getPreSignedImageHash(keysignPayload: payload)
        XCTAssertEqual(first, second)
    }

    func testNativeSendSignsItsPricedFeeAndGasLimit() throws {
        let gasLimit = QBTCHelper.defaultGasLimit
        let fee = QBTCNativeSendFee.amount(minimumGasPrice: "0.0025qbtc", gasLimit: gasLimit)
        let payload = Self.makeSendPayload(gas: fee, gasLimit: gasLimit)
        let helper = QBTCHelper.create()
        let hash = try XCTUnwrap(helper.getPreSignedImageHash(keysignPayload: payload).first)
        let result = try helper.getSignedTransaction(
            keysignPayload: payload,
            signatures: [hash: DilithiumKeysignResponse(msg: hash, signature: Self.fakeSignatureHex)]
        )
        // The synthetic TxRaw pins fee.amount = 750 qbtc base units and gas_limit = 300000.
        XCTAssertEqual(
            result.rawTransaction,
            "{\"tx_bytes\":\"CpABCo0BChwvY29zbW9zLmJhbmsudjFiZXRhMS5Nc2dTZW5kEm0KK3FidGMxbG0wbXd2dDhwa255bWxyYXQzejJzbHJwejB1bjQ1Z2hwMWN4MXMSK3FidGMxM3ZwMjhrbWZ4M2t6bm11a3cyMGV2OGdmazh0eXl0NDJnY3FheXoaEQoEcWJ0YxIJMTAwMDAwMDAwEmIKTQpCCh0vY29zbW9zLmNyeXB0by5tbGRzYTY1LlB1YktleRIhCh86Lx4NnIt6aVhHNiUUDw4NDAsKCQgHBgUEAwIBAAECEgUKAwjoBxgCEhEKCwoEcWJ0YxIDNzUwEOCnEhpAq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urq6urqw==\",\"mode\":\"BROADCAST_MODE_SYNC\"}"
        )
    }
}
