//
//  QBTCClaimViewModelTests.swift
//  VultisigAppTests
//
//  Covers coin resolution and error routing for the claim selection screen.
//

@testable import VultisigApp
import XCTest

@MainActor
final class QBTCClaimViewModelTests: XCTestCase {

    private static let pubKeyECDSA = "023e4b76861289ad4528b33c2fd21b3a5160cd37b3294234914e21efb6ed4a452b"
    private static let hexChainCode = "c9b189a8232b872b8d9ccd867d0db316dd10f56e729c310fe072adf5fd204ae7"

    /// A DKLS vault (so `supportsQbtcClaim` is true) that is NOT
    /// quantum-capable — it has no ML-DSA-65 key, so QBTC can't be derived.
    func testBlocksOnMissingQbtcCoinForNonQuantumVault() async {
        let vault = Vault(name: "v")
        vault.pubKeyECDSA = Self.pubKeyECDSA
        vault.hexChainCode = Self.hexChainCode
        vault.publicKeyMLDSA65 = nil

        let viewModel = QBTCClaimViewModel(vault: vault)
        await viewModel.load()

        XCTAssertEqual(
            viewModel.state,
            .blocked(reason: .missingCoin(chainName: Chain.qbtc.name)),
            "A non-quantum vault must block on the QBTC coin it cannot derive"
        )
        XCTAssertNil(viewModel.resolvedCoins)
    }

    func testMalformedProcessedHeightShowsUtxoFetchFailure() async {
        let viewModel = makeViewModel(processedHeight: "invalid")
        await viewModel.load()

        XCTAssertEqual(
            viewModel.state,
            .blocked(reason: .utxoFetchFailed(message: QBTCChainServiceError.invalidParamValue("invalid").localizedDescription))
        )
        XCTAssertFalse(viewModel.isLoading)
    }

    func testMalformedConfirmationThresholdShowsUtxoFetchFailure() async {
        let viewModel = makeViewModel(threshold: "invalid")
        await viewModel.load()

        XCTAssertEqual(
            viewModel.state,
            .blocked(reason: .utxoFetchFailed(message: QBTCChainServiceError.invalidParamValue("invalid").localizedDescription))
        )
    }

    func testMalformedKillSwitchFailsClosed() async {
        let viewModel = makeViewModel(killSwitch: "invalid")
        await viewModel.load()

        XCTAssertEqual(viewModel.state, .blocked(reason: .killSwitchClosed))
    }

    func testKillSwitchTransportFailureFailsClosed() async {
        let viewModel = makeViewModel(killSwitch: nil)
        await viewModel.load()

        XCTAssertEqual(viewModel.state, .blocked(reason: .killSwitchClosed))
    }

    func testDisabledClaimsTakePrecedenceOverUtxoFetchFailure() async {
        let viewModel = makeViewModel(killSwitch: "1", processedHeight: "invalid")
        await viewModel.load()

        XCTAssertEqual(viewModel.state, .blocked(reason: .killSwitchClosed))
    }

    private func makeViewModel(
        killSwitch: String? = "0",
        threshold: String = "4320",
        processedHeight: String = "981987"
    ) -> QBTCClaimViewModel {
        let btcAddress = "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"
        let txid = String(repeating: "ab", count: 32)
        let vault = Vault(name: "v")
        vault.libType = .DKLS
        vault.coins = [
            Coin(asset: .make(chain: .bitcoin, ticker: "BTC"), address: btcAddress, hexPublicKey: Self.pubKeyECDSA),
            Coin(asset: .make(chain: .qbtc, ticker: "QBTC"), address: "qbtc1abc", hexPublicKey: String(repeating: "ab", count: 1952))
        ]

        let blockchairBody = """
        {
            "data": {
                "\(btcAddress)": {
                    "utxo": [{
                        "block_id": 975000,
                        "transaction_hash": "\(txid)",
                        "index": 0,
                        "value": 50000
                    }]
                }
            }
        }
        """
        let blockchairClient = ClaimLoadHTTPClient { _ in blockchairBody }
        let chainClient = ClaimLoadHTTPClient { path in
            switch path {
            case "/qbtc/v1/params/ClaimWithProofDisabled":
                guard let killSwitch else { throw HTTPError.statusCode(503, nil) }
                return #"{"param":{"key":"ClaimWithProofDisabled","value":"\#(killSwitch)"}}"#
            case "/qbtc/v1/params/MinUtxoConfirmationBlocks":
                return #"{"param":{"key":"MinUtxoConfirmationBlocks","value":"\#(threshold)"}}"#
            case "/qbtc/v1/last_processed_block":
                return #"{"height":"\#(processedHeight)"}"#
            default:
                throw HTTPError.invalidResponse
            }
        }

        return QBTCClaimViewModel(
            vault: vault,
            chainService: QBTCChainService(httpClient: chainClient),
            blockchairService: BlockchairService(httpClient: blockchairClient)
        )
    }
}

private struct ClaimLoadHTTPClient: HTTPClientProtocol {
    let body: @Sendable (String) throws -> String

    // swiftlint:disable:next async_without_await
    func request(_ target: TargetType) async throws -> HTTPResponse<Data> {
        let url = try XCTUnwrap(URL(string: "https://example.test"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return HTTPResponse(data: Data(try body(target.path).utf8), response: response)
    }
}
