//
//  ZcashRpcModels.swift
//  VultisigApp
//
//  Zcash JSON-RPC models: `getblockchaininfo` (only `consensus.nextblock` is
//  read) and batched `gettxout` (only the result's presence is read).
//

import Foundation

struct ZcashBlockchainInfoResponse: Decodable {
    let result: ZcashBlockchainInfoResult?
}

struct ZcashBlockchainInfoResult: Decodable {
    let consensus: ZcashConsensus?
}

struct ZcashConsensus: Decodable {
    /// Branch id active for the chain tip (big-endian hex).
    let chaintip: String?
    /// Branch id active for the next block (big-endian hex, e.g. `5437f330`);
    /// the value signing must use so a tx mined after an upcoming upgrade is
    /// still accepted.
    let nextblock: String?
}

/// One `gettxout` call in a JSON-RPC batch. `params` is the node's positional
/// `[txid, vout]`; the mempool flag is left at its default (`true`), so an
/// output already spent by a pending transaction reads as spent.
struct ZcashTxOutRequest: Encodable {
    let id: Int
    let outPoint: Blockchair.BlockchairUtxo.OutPoint

    private enum CodingKeys: String, CodingKey {
        case jsonrpc, id, method, params
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("1.0", forKey: .jsonrpc)
        try container.encode(id, forKey: .id)
        try container.encode("gettxout", forKey: .method)
        var params = container.nestedUnkeyedContainer(forKey: .params)
        try params.encode(outPoint.transactionHash)
        try params.encode(outPoint.index)
    }
}

/// One reply in a `gettxout` batch. An explicit `null` result with no error
/// means the output is spent or never existed; a reply with neither `result`
/// nor `error` fails to decode instead of reading as spent.
struct ZcashTxOutReply: Decodable {
    let id: Int?
    let result: ZcashTxOut?
    let error: ZcashRpcError?

    private enum CodingKeys: String, CodingKey {
        case id, result, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        error = try container.decodeIfPresent(ZcashRpcError.self, forKey: .error)
        guard error != nil || container.contains(.result) else {
            throw DecodingError.keyNotFound(
                CodingKeys.result,
                .init(codingPath: container.codingPath, debugDescription: "gettxout reply has neither result nor error")
            )
        }
        result = try container.decodeIfPresent(ZcashTxOut.self, forKey: .result)
    }
}

/// An unspent output. `value` is required only so a non-object result
/// fails to decode instead of reading as unspent.
struct ZcashTxOut: Decodable {
    let value: Decimal
}

struct ZcashRpcError: Decodable {
    let code: Int
    let message: String
}
