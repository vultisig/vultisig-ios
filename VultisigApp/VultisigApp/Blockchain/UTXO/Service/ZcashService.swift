//
//  ZcashService.swift
//  VultisigApp
//

import Foundation
import OSLog

private let logger = Log.chain.service

/// Zcash node lookups: the active consensus branch id carried on the
/// transaction plan, and which outpoints are still unspent.
///
/// The branch id changes at every Zcash network upgrade, so a compiled-in
/// constant goes stale and makes every ZEC send / SwapKit swap sign with the
/// wrong id and get rejected chain-wide until the app ships a new release.
/// Resolving it from the node at send time keeps signing correct across
/// upgrades with no code change.
actor ZcashService {

    static let shared = ZcashService()

    private let httpClient: HTTPClientProtocol
    private var cachedBranchId: String?
    private var cachedAt: Date?
    private var inFlight: Task<String?, Never>?

    init(httpClient: HTTPClientProtocol = HTTPClient()) {
        self.httpClient = httpClient
    }

    /// One hour: the branch id only changes at a network upgrade, so a single
    /// keysign's preimage-hash and final-compile passes (and repeated sends)
    /// all read the same cached value, keeping the digest stable across them.
    private let cacheTTL: TimeInterval = 60 * 60

    /// Resolves the active consensus branch id for the next block, as
    /// the little-endian hex string WalletCore expects on the plan (e.g.
    /// `30f33754`). The node reports it big-endian (`consensus.nextblock`, e.g.
    /// `5437f330`); this reverses the four bytes.
    ///
    /// Returns `nil` when the RPC is unreachable or the response is malformed;
    /// signing then refuses to proceed (there is no compiled-in fallback, since
    /// a stale branch id yields a network-rejected tx). The branch id is a
    /// network-global fact, so every device that resolves it at signing time
    /// agrees, keeping MPC co-signers in sync.
    func getConsensusBranchIdHex() async -> String? {
        if let cached = freshCachedBranchId() {
            return cached
        }
        // Dedupe concurrent co-sign rounds so they issue a single network call.
        if let inFlight {
            return await inFlight.value
        }
        let task = Task { await fetchBranchId() }
        inFlight = task
        let fetched = await task.value
        inFlight = nil
        // Only cache successful fetches so a transient RPC failure doesn't pin
        // the wallet to that failure for a whole hour.
        if let fetched {
            cachedBranchId = fetched
            cachedAt = Date()
        }
        return fetched
    }

    /// Outpoints per `gettxout` batch. The proxy serves 500 and fails at 1000.
    static let txOutBatchSize = 100

    /// Returns the subset of `outPoints` the node reports as unspent, mempool
    /// spends included. Throws on any transport or RPC error, or a batch reply
    /// that does not answer every call exactly once.
    func unspentOutPoints(
        _ outPoints: [Blockchair.BlockchairUtxo.OutPoint]
    ) async throws -> Set<Blockchair.BlockchairUtxo.OutPoint> {
        var unspent: Set<Blockchair.BlockchairUtxo.OutPoint> = []
        for start in stride(from: 0, to: outPoints.count, by: Self.txOutBatchSize) {
            try Task.checkCancellation()
            let end = min(start + Self.txOutBatchSize, outPoints.count)
            let batch = Array(outPoints[start..<end])
            let replies = try await httpClient.request(
                ZcashAPI.getTxOuts(outPoints: batch),
                responseType: [ZcashTxOutReply].self
            ).data
            unspent.formUnion(try Self.unspent(in: batch, replies: replies))
        }
        return unspent
    }

    static func unspent(
        in batch: [Blockchair.BlockchairUtxo.OutPoint],
        replies: [ZcashTxOutReply]
    ) throws -> Set<Blockchair.BlockchairUtxo.OutPoint> {
        var isUnspentById: [Int: Bool] = [:]
        for reply in replies {
            if let error = reply.error {
                throw TxOutLookupError.rpcError(code: error.code, message: error.message)
            }
            guard let id = reply.id, batch.indices.contains(id), isUnspentById[id] == nil else {
                throw TxOutLookupError.unmatchedReply(id: reply.id)
            }
            isUnspentById[id] = reply.result != nil
        }
        var unspent: Set<Blockchair.BlockchairUtxo.OutPoint> = []
        for (id, outPoint) in batch.enumerated() {
            guard let isUnspent = isUnspentById[id] else {
                throw TxOutLookupError.missingReply(id: id)
            }
            if isUnspent { unspent.insert(outPoint) }
        }
        return unspent
    }

    enum TxOutLookupError: Error {
        case rpcError(code: Int, message: String)
        case unmatchedReply(id: Int?)
        case missingReply(id: Int)
    }

    private func freshCachedBranchId() -> String? {
        guard let cachedBranchId, let cachedAt,
              Date().timeIntervalSince(cachedAt) < cacheTTL else {
            return nil
        }
        return cachedBranchId
    }

    private func fetchBranchId() async -> String? {
        do {
            let response = try await httpClient.request(
                ZcashAPI.getBlockchainInfo,
                responseType: ZcashBlockchainInfoResponse.self
            )
            guard let nextBlock = response.data.result?.consensus?.nextblock, !nextBlock.isEmpty else {
                logger.warning("Zcash getblockchaininfo returned no consensus.nextblock branch id")
                return nil
            }
            return Self.reverseHexBytes(nextBlock)
        } catch {
            logger.error("Failed to fetch Zcash consensus branch id: \(error.localizedDescription)")
            return nil
        }
    }

    /// Reverses the byte order of a 4-byte (8 hex char) big-endian branch id
    /// into the little-endian form WalletCore reads from the plan. Returns
    /// `nil` for any input that is not exactly four hex bytes so a malformed
    /// RPC response makes signing refuse rather than use a bad sighash.
    static func reverseHexBytes(_ hex: String) -> String? {
        guard hex.count == 8, hex.allSatisfy(\.isHexDigit) else {
            logger.warning("Zcash branch id '\(hex)' is not a 4-byte hex value")
            return nil
        }
        let chars = Array(hex)
        let bytes = stride(from: 0, to: chars.count, by: 2).map { String(chars[$0...$0 + 1]) }
        return bytes.reversed().joined().lowercased()
    }
}
