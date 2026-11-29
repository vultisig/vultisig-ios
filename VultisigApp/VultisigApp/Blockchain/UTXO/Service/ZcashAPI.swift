//
//  ZcashAPI.swift
//  VultisigApp
//

import Foundation

/// Zcash JSON-RPC endpoints proxied through `api.vultisig.com/zcash`.
enum ZcashAPI: TargetType {
    /// `getblockchaininfo` — used to read the active consensus branch id
    /// (`consensus.nextblock`).
    case getBlockchainInfo
    /// Batched `gettxout`, one call per outpoint, ids matching array positions.
    case getTxOuts(outPoints: [Blockchair.BlockchairUtxo.OutPoint])

    var baseURL: URL {
        URL(string: "https://api.vultisig.com")!
    }

    var path: String {
        "/zcash/"
    }

    var method: HTTPMethod {
        .post
    }

    var task: HTTPTask {
        switch self {
        case .getBlockchainInfo:
            let body: [String: Any] = [
                "jsonrpc": "1.0",
                "id": "vultisig",
                "method": "getblockchaininfo",
                "params": [String]()
            ]
            return .requestParameters(body, .jsonEncoding)
        case .getTxOuts(let outPoints):
            let calls = outPoints.enumerated().map { id, outPoint in ZcashTxOutRequest(id: id, outPoint: outPoint) }
            return .requestCodable(calls, .jsonEncoding)
        }
    }

    var headers: [String: String]? {
        ["Content-Type": "application/json"]
    }
}
