//
//  ZcashSpentUtxoFilterTests.swift
//  VultisigAppTests
//

@testable import VultisigApp
import XCTest

private let testAddress = "t1bjJUUESDGx57t146rd5oFdGkN6meUzg7S"

final class ZcashSpentUtxoFilterTests: XCTestCase {

    private static let address = testAddress
    private static let unspentHash = String(repeating: "a", count: 64)
    private static let spentHash = String(repeating: "b", count: 64)

    private typealias OutPoint = Blockchair.BlockchairUtxo.OutPoint

    // MARK: - gettxout batch

    func testTxOutRequestEncodesPositionalTxidAndIndex() throws {
        let request = ZcashTxOutRequest(id: 3, outPoint: OutPoint(transactionHash: Self.unspentHash, index: 1))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])

        XCTAssertEqual(json["jsonrpc"] as? String, "1.0")
        XCTAssertEqual(json["id"] as? Int, 3)
        XCTAssertEqual(json["method"] as? String, "gettxout")
        let params = try XCTUnwrap(json["params"] as? [Any])
        XCTAssertEqual(params.count, 2)
        XCTAssertEqual(params[0] as? String, Self.unspentHash)
        XCTAssertEqual(params[1] as? Int, 1)
    }

    func testGetTxOutsTargetNumbersCallsByPosition() throws {
        let target = ZcashAPI.getTxOuts(outPoints: [outPoint(Self.unspentHash), outPoint(Self.spentHash)])
        guard case .requestCodable(let body, _) = target.task else {
            return XCTFail("getTxOuts must send a JSON body, got \(target.task)")
        }
        let calls = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [[String: Any]])

        XCTAssertEqual(calls.compactMap { $0["id"] as? Int }, [0, 1])
        XCTAssertEqual(calls.compactMap { ($0["params"] as? [Any])?.first as? String }, [Self.unspentHash, Self.spentHash])
    }

    func testNonObjectResultThrowsInsteadOfReadingUnspent() {
        XCTAssertThrowsError(try decodeReplies("""
        [{"id":0,"result":false,"error":null}]
        """))
    }

    func testNullResultIsSpentAndRepliesMatchById() throws {
        let batch = [outPoint(Self.unspentHash), outPoint(Self.spentHash)]
        let replies = try decodeReplies("""
        [{"id":1,"result":null,"error":null},{"id":0,"result":{"value":0.5},"error":null}]
        """)

        XCTAssertEqual(try ZcashService.unspent(in: batch, replies: replies), [outPoint(Self.unspentHash)])
    }

    func testReplyWithoutResultOrErrorThrowsInsteadOfReadingSpent() {
        XCTAssertThrowsError(try decodeReplies("""
        [{"id":0}]
        """))
    }

    func testRpcErrorThrows() throws {
        let replies = try decodeReplies("""
        [{"id":0,"result":null,"error":{"code":-8,"message":"bad txid"}}]
        """)

        XCTAssertThrowsError(try ZcashService.unspent(in: [outPoint(Self.unspentHash)], replies: replies))
    }

    func testMissingReplyThrows() throws {
        let replies = try decodeReplies("""
        [{"id":0,"result":{"value":0.5},"error":null}]
        """)

        XCTAssertThrowsError(
            try ZcashService.unspent(in: [outPoint(Self.unspentHash), outPoint(Self.spentHash)], replies: replies)
        )
    }

    func testDuplicateOrUnknownReplyIdThrows() throws {
        let duplicate = try decodeReplies("""
        [{"id":0,"result":null,"error":null},{"id":0,"result":{"value":0.5},"error":null}]
        """)
        let unknown = try decodeReplies("""
        [{"id":7,"result":{"value":0.5},"error":null}]
        """)

        XCTAssertThrowsError(try ZcashService.unspent(in: [outPoint(Self.unspentHash)], replies: duplicate))
        XCTAssertThrowsError(try ZcashService.unspent(in: [outPoint(Self.unspentHash)], replies: unknown))
    }

    // MARK: - BlockchairService filter

    func testSpentRowIsDroppedFromBalanceAndSpendableSet() async throws {
        let stub = NodeAndBlockchairStub(rows: [row(Self.unspentHash, value: 70_000), row(Self.spentHash, value: 900_000)],
                                         reportedBalance: 970_000,
                                         unspent: [outPoint(Self.unspentHash)])
        let service = makeService(stub)

        let entry = try await service.fetchBlockchairData(coin: zcashMeta(), address: Self.address)
        let cachedEntry = await service.getByKey(key: "\(Self.address)-zcash")
        let cached = try XCTUnwrap(cachedEntry)

        let snapshot = try BalanceService.utxoBalanceSnapshot(from: entry, dustThreshold: 0, ownUnconfirmedTxHashes: [])
        XCTAssertEqual(snapshot.rawBalance, "70000")
        XCTAssertEqual(entry.address?.balance, 70_000)
        XCTAssertEqual(entry.address?.unspentOutputCount, 1)

        let selected = SpendableUtxos.select(from: cached.utxo ?? [], dustThreshold: 0, ownUnconfirmedTxHashes: [])
        XCTAssertEqual(selected.map(\.hash), [Self.unspentHash])
    }

    func testAllRowsSpentReadsZeroInsteadOfThrowing() async throws {
        let stub = NodeAndBlockchairStub(rows: [row(Self.spentHash, value: 900_000)], reportedBalance: 900_000, unspent: [])

        let entry = try await makeService(stub).fetchBlockchairData(coin: zcashMeta(), address: Self.address)

        let snapshot = try BalanceService.utxoBalanceSnapshot(from: entry, dustThreshold: 0, ownUnconfirmedTxHashes: [])
        XCTAssertEqual(snapshot.rawBalance, "0")
    }

    func testNoRowsLeavesProviderAggregateForTheBalanceGuard() async throws {
        let stub = NodeAndBlockchairStub(rows: [], reportedBalance: 900_000, unspent: [])

        let entry = try await makeService(stub).fetchBlockchairData(coin: zcashMeta(), address: Self.address)

        XCTAssertTrue(stub.nodeBatchSizes.isEmpty)
        XCTAssertThrowsError(try BalanceService.utxoBalanceSnapshot(from: entry, dustThreshold: 0, ownUnconfirmedTxHashes: []))
    }

    func testNodeFailureThrowsAndKeepsPreviousCache() async throws {
        let stub = NodeAndBlockchairStub(rows: [row(Self.unspentHash, value: 70_000)], reportedBalance: 70_000,
                                         unspent: [outPoint(Self.unspentHash)])
        let service = makeService(stub)
        _ = try await service.fetchBlockchairData(coin: zcashMeta(), address: Self.address)

        stub.nodeFails = true
        stub.rows.append(row(Self.spentHash, value: 900_000))
        do {
            _ = try await service.fetchBlockchairData(coin: zcashMeta(), address: Self.address)
            XCTFail("a failed node lookup must not return the unchecked rows")
        } catch {}

        let cachedEntry = await service.getByKey(key: "\(Self.address)-zcash")
        let cached = try XCTUnwrap(cachedEntry)
        XCTAssertEqual(cached.utxo?.compactMap(\.transactionHash), [Self.unspentHash])
    }

    func testLookupIsBatchedInHundreds() async throws {
        let hashes = (0..<250).map { String(format: "%064x", $0) }
        let stub = NodeAndBlockchairStub(rows: hashes.map { row($0, value: 1_000) }, reportedBalance: 250_000,
                                         unspent: Set(hashes.map { outPoint($0) }))

        let entry = try await makeService(stub).fetchBlockchairData(coin: zcashMeta(), address: Self.address)

        XCTAssertEqual(stub.nodeBatchSizes, [100, 100, 50])
        XCTAssertEqual(entry.utxo?.count, 250)
    }

    func testNonZcashChainMakesNoNodeCall() async throws {
        let stub = NodeAndBlockchairStub(rows: [row(Self.spentHash, value: 900_000)], reportedBalance: 900_000, unspent: [])
        let btc = CoinMeta.make(chain: .bitcoin, ticker: "BTC", decimals: 8, isNativeToken: true)

        let entry = try await makeService(stub).fetchBlockchairData(coin: btc, address: Self.address)

        XCTAssertTrue(stub.nodeBatchSizes.isEmpty)
        XCTAssertEqual(entry.utxo?.count, 1)
    }

    // MARK: - Helpers

    private func makeService(_ stub: NodeAndBlockchairStub) -> BlockchairService {
        BlockchairService(httpClient: stub, zcashService: ZcashService(httpClient: stub))
    }

    private func zcashMeta() -> CoinMeta {
        CoinMeta.make(chain: .zcash, ticker: "ZEC", decimals: 8, isNativeToken: true)
    }

    private func outPoint(_ hash: String) -> OutPoint {
        OutPoint(transactionHash: hash, index: 0)
    }

    private func row(_ hash: String, value: Int) -> Blockchair.BlockchairUtxo {
        Blockchair.BlockchairUtxo(blockId: 3_363_430, transactionHash: hash, index: 0, value: value)
    }

    private func decodeReplies(_ json: String) throws -> [ZcashTxOutReply] {
        try JSONDecoder().decode([ZcashTxOutReply].self, from: Data(json.utf8))
    }
}

/// Serves one Blockchair dashboard page for the test address and answers
/// `gettxout` batches from a fixed unspent set. `@unchecked` because all
/// mutable state is guarded by `lock`.
private final class NodeAndBlockchairStub: HTTPClientProtocol, @unchecked Sendable {

    private let lock = NSLock()
    private var _rows: [Blockchair.BlockchairUtxo]
    private var _nodeFails = false
    private var _nodeBatchSizes: [Int] = []
    private let reportedBalance: Int
    private let unspent: Set<Blockchair.BlockchairUtxo.OutPoint>

    var rows: [Blockchair.BlockchairUtxo] {
        get { lock.withLock { _rows } }
        set { lock.withLock { _rows = newValue } }
    }
    var nodeFails: Bool {
        get { lock.withLock { _nodeFails } }
        set { lock.withLock { _nodeFails = newValue } }
    }
    var nodeBatchSizes: [Int] { lock.withLock { _nodeBatchSizes } }

    init(rows: [Blockchair.BlockchairUtxo], reportedBalance: Int, unspent: Set<Blockchair.BlockchairUtxo.OutPoint>) {
        self._rows = rows
        self.reportedBalance = reportedBalance
        self.unspent = unspent
    }

    // swiftlint:disable:next async_without_await
    func request(_ target: TargetType) async throws -> HTTPResponse<Data> {
        let body: Data
        if case .getTxOuts(let outPoints)? = target as? ZcashAPI {
            lock.withLock { _nodeBatchSizes.append(outPoints.count) }
            guard !nodeFails else { throw HTTPError.statusCode(500, nil) }
            let replies = outPoints.enumerated().map { id, outPoint in
                ["id": id, "result": unspent.contains(outPoint) ? ["value": 0.1] : NSNull(), "error": NSNull()] as [String: Any]
            }
            body = try JSONSerialization.data(withJSONObject: replies)
        } else if target is BlockchairAPI {
            let utxo = rows.map { row in
                ["block_id": row.blockId ?? 0, "transaction_hash": row.transactionHash ?? "", "index": row.index ?? 0,
                 "value": row.value ?? 0] as [String: Any]
            }
            let entry: [String: Any] = [
                "address": ["balance": reportedBalance, "unspent_output_count": utxo.count],
                "utxo": utxo
            ]
            body = try JSONSerialization.data(withJSONObject: ["data": [testAddress: entry]])
        } else {
            throw HTTPError.invalidURL
        }
        // swiftlint:disable:next force_unwrapping
        let response = HTTPURLResponse(url: URL(string: "https://example.test")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return HTTPResponse(data: body, response: response)
    }
}
