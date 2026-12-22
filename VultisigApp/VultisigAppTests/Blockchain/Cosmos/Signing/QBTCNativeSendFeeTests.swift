//
//  QBTCNativeSendFeeTests.swift
//  VultisigAppTests
//

@testable import VultisigApp
import XCTest

final class QBTCNativeSendFeeTests: XCTestCase {
    func testPricesTheSignedGasLimitUsingTheConfiguredMinimum() {
        XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: "0.002500000000000000qbtc", gasLimit: 300_000), 750)
        XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: "0.0025qbtc", gasLimit: 300_001), 751)
        XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: "0.000000000000000001qbtc", gasLimit: 300_000), 1)
    }

    func testSelectsTheQBTCDenominationAndFollowsHigherPrices() {
        XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: "0.025uatom,0.03qbtc", gasLimit: 300_000), 9_000)
    }

    func testFallsBackForUnusablePrices() {
        let prices: [String?] = [nil, "", "invalid", "0.0025uatom", "0qbtc", "1000qbtc"]
        for price in prices {
            XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: price, gasLimit: 300_000), 7_500)
        }
    }

    func testFallsBackWhenTheFirstQBTCPriceIsOutOfRange() {
        XCTAssertEqual(QBTCNativeSendFee.amount(minimumGasPrice: "1000qbtc,0.0025qbtc", gasLimit: 300_000), 7_500)
    }

    func testFetchesTheNodeConfigAndPricesTheSend() async throws {
        let service = makeService(json: #"{"minimum_gas_price":"0.0025qbtc"}"#)
        let fee = try await service.fetchQbtcSendFee(gasLimit: QBTCHelper.defaultGasLimit)
        XCTAssertEqual(fee, 750)
    }

    func testFallsBackWhenRequestFailsOrResponseCannotBeDecoded() async throws {
        for json in [nil, "{}", #"{"minimum_gas_price":42}"#] {
            let fee = try await makeService(json: json).fetchQbtcSendFee(gasLimit: QBTCHelper.defaultGasLimit)
            XCTAssertEqual(fee, 7_500)
        }
    }

    private func makeService(json: String?) -> CosmosServiceStruct {
        CosmosServiceStruct(config: CosmosServiceConfig(chain: .qbtc, resolver: FeeTestResolver()), httpClient: FeeConfigHTTPClient(json: json))
    }
}

private struct FeeTestResolver: RPCEndpointResolving {
    func url(for _: Chain) -> String? { nil }
}

private struct FeeConfigHTTPClient: HTTPClientProtocol {
    let json: String?

    func request(_ target: TargetType) async throws -> HTTPResponse<Data> { // swiftlint:disable:this async_without_await
        XCTAssertEqual(target.path, "/cosmos/base/node/v1beta1/config")
        XCTAssertEqual(target.timeoutInterval, 3)
        guard let json else { throw HTTPError.timeout }
        let response = try XCTUnwrap(HTTPURLResponse(url: target.baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        return HTTPResponse(data: Data(json.utf8), response: response)
    }
}
