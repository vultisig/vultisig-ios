//
//  QBTCUtxoStatusTests.swift
//  VultisigAppTests
//
//  Tests for the per-UTXO chain-state filter that drops already-claimed
//  and not-yet-indexed UTXOs from the selection screen. Covers all three
//  documented response shapes (claimable / claimed / 404), plus the
//  transient failure path.
//

@testable import VultisigApp
import XCTest

final class QBTCUtxoStatusTests: XCTestCase {
    private static let txid1 = String(repeating: "aa", count: 32)
    private static let txid2 = String(repeating: "bb", count: 32)
    private static let txid3 = String(repeating: "cc", count: 32)

    // MARK: - fetchUtxoStatus

    func testFetchUtxoStatusDecodesClaimable() async throws {
        let json = #"{"utxo":{"txid":"\#(Self.txid1)","entitled_amount":"100000"}}"#
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: json)
        ])
        let service = QBTCChainService(httpClient: mock)

        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)

        XCTAssertEqual(status, .claimable(entitledAmount: 100_000, blockHeight: 0))
    }

    func testFetchUtxoStatusReportsClaimedWhenEntitledAmountIsZero() async throws {
        let json = #"{"utxo":{"txid":"\#(Self.txid1)","entitled_amount":"0"}}"#
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: json)
        ])
        let service = QBTCChainService(httpClient: mock)

        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)

        XCTAssertEqual(status, .claimed)
    }

    func testFetchUtxoStatusReportsClaimedWhenDefaultEntitlementIsOmitted() async throws {
        let json = #"{"utxo":{"txid":"\#(Self.txid1)"}}"#
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: json)
        ]))
        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)
        XCTAssertEqual(status, .claimed)
    }

    func testFetchUtxoStatusRejectsWrongOutputIndex() async {
        let json = #"{"utxo":{"txid":"\#(Self.txid1)","vout":1,"entitled_amount":"100000"}}"#
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: json)
        ]))
        do {
            _ = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)
            XCTFail("A response for a different outpoint cannot establish eligibility")
        } catch HTTPError.invalidResponse {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFetchUtxoStatusReportsNotIndexedOn404() async throws {
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .notFound
        ])
        let service = QBTCChainService(httpClient: mock)

        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)

        XCTAssertEqual(status, .notIndexed)
    }

    func testFetchUtxoStatusUsesRegisteredBlockHeight() async throws {
        let json = #"{"utxo":{"txid":"\#(Self.txid1)","entitled_amount":"100000","block_height":"981000"}}"#
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: json)
        ]))
        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)
        XCTAssertEqual(status, .claimable(entitledAmount: 100_000, blockHeight: 981_000))
    }

    func testFetchUtxoStatusRecognizesGatewayNotIndexedError() async throws {
        let body = #"{"code":2,"message":"UTXO not found: txid=\#(Self.txid1) vout=0"}"#
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .failure(HTTPError.statusCode(500, Data(body.utf8)))
        ]))
        let status = try await service.fetchUtxoStatus(txid: Self.txid1, vout: 0)
        XCTAssertEqual(status, .notIndexed)
    }

    // MARK: - filterClaimable

    func testFilterClaimableDropsClaimedAndNotIndexed() async throws {
        let utxos = [
            ClaimableUtxo(txid: Self.txid1, vout: 0, amount: 100_000, blockHeight: nil), // claimable
            ClaimableUtxo(txid: Self.txid2, vout: 1, amount: 200_000, blockHeight: nil), // claimed
            ClaimableUtxo(txid: Self.txid3, vout: 2, amount: 300_000, blockHeight: nil)  // not indexed
        ]
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: #"{"utxo":{"txid":"\#(Self.txid1)","entitled_amount":"100000"}}"#),
            "/qbtc/v1/utxo/\(Self.txid2)/1": .ok(body: #"{"utxo":{"txid":"\#(Self.txid2)","vout":1,"entitled_amount":"0"}}"#),
            "/qbtc/v1/utxo/\(Self.txid3)/2": .notFound
        ])
        let service = QBTCChainService(httpClient: mock)

        let filtered = try await service.filterClaimable(utxos)

        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].txid, Self.txid1)
        XCTAssertEqual(filtered[0].vout, 0)
    }

    func testFilterClaimableReplacesAmountWithEntitledAmount() async throws {
        // Blockchair reports 500_000; chain says only 400_000 is entitled.
        // The total in the UI must reflect what the chain will mint, so we
        // overwrite the amount on the way through.
        let utxos = [ClaimableUtxo(txid: Self.txid1, vout: 0, amount: 500_000, blockHeight: nil)]
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .ok(body: #"{"utxo":{"txid":"\#(Self.txid1)","entitled_amount":"400000"}}"#)
        ])
        let service = QBTCChainService(httpClient: mock)

        let filtered = try await service.filterClaimable(utxos)

        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].amount, 400_000)
    }

    func testFilterClaimableThrowsOnTransientError() async {
        let utxo = ClaimableUtxo(txid: Self.txid1, vout: 0, amount: 100_000, blockHeight: 1)
        let mock = MockUtxoHTTPClient(routes: [
            "/qbtc/v1/utxo/\(Self.txid1)/0": .failure(MockError.boom)
        ])
        do {
            _ = try await QBTCChainService(httpClient: mock).filterClaimable([utxo])
            XCTFail("Unverified UTXOs must not become eligible")
        } catch {
            // A transient failure surfaces as a retryable load error.
        }
    }

    func testFilterClaimablePreservesInputOrder() async throws {
        // Parallel TaskGroup completion order is non-deterministic; the
        // collector must restore input order so the UI doesn't shuffle.
        let utxos = (0..<5).map { i in
            // Use (i+1) so no amount is 0 — entitled_amount=0 would be
            // interpreted as already-claimed and filtered out.
            ClaimableUtxo(txid: String(repeating: String(format: "%02x", i), count: 32), vout: UInt32(i), amount: UInt64((i + 1) * 1000), blockHeight: nil)
        }
        var routes: [String: MockResponse] = [:]
        for utxo in utxos {
            let body = #"{"utxo":{"txid":"\#(utxo.txid)","vout":\#(utxo.vout),"entitled_amount":"\#(utxo.amount)"}}"#
            routes["/qbtc/v1/utxo/\(utxo.txid)/\(utxo.vout)"] = .ok(body: body)
        }
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: routes))

        let filtered = try await service.filterClaimable(utxos)

        XCTAssertEqual(filtered.map(\.txid), utxos.map(\.txid))
    }

    func testFilterClaimableHandlesEmptyInput() async throws {
        let service = QBTCChainService(httpClient: MockUtxoHTTPClient(routes: [:]))
        let filtered = try await service.filterClaimable([])
        XCTAssertEqual(filtered, [])
    }
}

// MARK: - Test doubles

private enum MockResponse {
    case ok(body: String)
    case notFound
    case failure(Error)
}

private enum MockError: Error {
    case boom
    case unexpectedRoute(String)
}

private final class MockUtxoHTTPClient: HTTPClientProtocol, @unchecked Sendable {
    private let routes: [String: MockResponse]

    init(routes: [String: MockResponse]) {
        self.routes = routes
    }

    // swiftlint:disable:next async_without_await
    func request(_ target: TargetType) async throws -> HTTPResponse<Data> {
        let path = target.path
        guard let route = routes[path] else {
            throw MockError.unexpectedRoute(path)
        }
        // swiftlint:disable:next force_unwrapping
        let url = URL(string: "https://example.test\(path)")!
        switch route {
        case .ok(let body):
            // swiftlint:disable:next force_unwrapping
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return HTTPResponse(data: Data(body.utf8), response: response)
        case .notFound:
            // swiftlint:disable:next force_unwrapping
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return HTTPResponse(data: Data(), response: response)
        case .failure(let error):
            throw error
        }
    }
}
