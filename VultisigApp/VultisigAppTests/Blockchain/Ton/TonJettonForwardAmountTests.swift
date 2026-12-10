//
//  TonJettonForwardAmountTests.swift
//  VultisigAppTests
//
//  The jetton forward amount is part of the signed bytes, so every co-signer
//  must derive it from `isActiveDestination` the same way. The expected hashes
//  are vultisig-sdk's `testdata/cross-encoder-golden/ton-jetton-transfer.json`
//  and `ton-jetton-transfer-inactive.json`.
//

@testable import VultisigApp
import BigInt
import WalletCore
import XCTest

final class TonJettonForwardAmountTests: XCTestCase {

    func testActiveDestinationForwardsOneNanoton() throws {
        try assertForwardAmount(
            isActiveDestination: true,
            forwardAmount: 1,
            signingHash: "5a40ec972429bd0519d95f8100cb979a136e6e000a2d2cee03bce6db83ef1dd7"
        )
    }

    func testInactiveDestinationForwardsNothing() throws {
        try assertForwardAmount(
            isActiveDestination: false,
            forwardAmount: 0,
            signingHash: "1012d0b8f7a0d6ffeec5081a3c1ea68a3b3ad594de860403bc31f3fbe3ba5c4d"
        )
    }

    private func assertForwardAmount(
        isActiveDestination: Bool,
        forwardAmount: BigInt,
        signingHash: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let payload = makePayload(isActiveDestination: isActiveDestination)

        let inputData = try TonHelper.getPreSignedInputData(keysignPayload: payload)
        let input = try TheOpenNetworkSigningInput(serializedBytes: inputData)
        let signedForwardAmount = BigInt(input.messages[0].jettonTransfer.forwardAmount.hexString, radix: 16)
        XCTAssertEqual(signedForwardAmount, forwardAmount, file: file, line: line)

        XCTAssertEqual(
            try TonHelper.getPreSignedImageHash(keysignPayload: payload),
            [signingHash],
            file: file,
            line: line
        )
    }

    private func makePayload(isActiveDestination: Bool) -> KeysignPayload {
        let meta = CoinMeta(
            chain: .ton,
            ticker: "USDT",
            logo: "usdt",
            decimals: 6,
            priceProviderId: "usdt",
            contractAddress: "0:" + String(repeating: "d", count: 64),
            isNativeToken: false
        )
        let coin = Coin(
            asset: meta,
            address: "UQCf6aQfV3vc8KLtPI_lROY64hUeR1oyNfdbwXB-gwDaKZmi",
            hexPublicKey: String(repeating: "a", count: 64)
        )

        return KeysignPayload(
            coin: coin,
            toAddress: "0:" + String(repeating: "b", count: 64),
            toAmount: 5_000_000,
            chainSpecific: .Ton(
                sequenceNumber: 7,
                expireAt: 1_800_000_000,
                bounceable: true,
                sendMaxAmount: false,
                jettonAddress: "0:" + String(repeating: "c", count: 64),
                isActiveDestination: isActiveDestination
            ),
            utxos: [],
            memo: nil,
            swapPayload: nil,
            approvePayload: nil,
            vaultPubKeyECDSA: "",
            vaultLocalPartyID: "",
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
