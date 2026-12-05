//
//  DilithiumKeysign.swift
//  VultisigApp
//
//  Created by Claude on 12/2/2026.
//

import Foundation
import vscore
import OSLog
import Mediator
import Tss

struct DilithiumKeysignResponse: Codable {
    let msg: String              // Message hash that was signed (hex)
    let signature: String        // Raw ML-DSA-65 signature (hex, 3309 bytes)

    func toJson() throws -> Data {
        return try JSONEncoder().encode(self)
    }
}

private let logger = Log.keysign.network

final class DilithiumKeysign {
    let keysignCommittee: [String]
    let mediatorURL: String
    let sessionID: String
    let messageToSign: [String]
    let vault: Vault
    let encryptionKeyHex: String
    let isInitiateDevice: Bool
    let localPartyID: String
    let chainPath: String
    let publicKey: String
    var messenger: DKLSMessenger?
    var cache = NSCache<NSString, AnyObject>()
    var ceremonyWatchdog = CeremonyWatchdog(hardLimit: nil)
    var signatures = [String: DilithiumKeysignResponse]()
    let MLDSA_LIB_OK: vscore.mldsa_error = .init(0)
    private let httpClient: HTTPClientProtocol

    init(keysignCommittee: [String],
         mediatorURL: String,
         sessionID: String,
         messageToSign: [String],
         vault: Vault,
         encryptionKeyHex: String,
         chainPath: String,
         isInitiateDevice: Bool,
         publicKey: String,
         httpClient: HTTPClientProtocol = HTTPClient()) {
        self.keysignCommittee = keysignCommittee
        self.mediatorURL = mediatorURL
        self.sessionID = sessionID
        self.messageToSign = messageToSign
        self.vault = vault
        self.encryptionKeyHex = encryptionKeyHex
        self.chainPath = chainPath
        self.isInitiateDevice = isInitiateDevice
        self.localPartyID = vault.localPartyID
        self.publicKey = publicKey
        self.httpClient = httpClient
    }

    func getSignatures() -> [String: DilithiumKeysignResponse] {
        return self.signatures
    }

    func getKeyshareString() -> String? {
        return vault.getKeyshare(pubKey: self.publicKey)
    }

    func getKeyshareBytes() throws -> [UInt8] {
        guard let localKeyshare = getKeyshareString() else {
            throw HelperError.runtimeError("fail to get local keyshare")
        }
        let keyshareData = Data(base64Encoded: localKeyshare)
        guard let keyshareData else {
            throw HelperError.runtimeError("fail to decode keyshare")
        }
        return [UInt8](keyshareData)
    }

    func getDilithiumKeyshareID() throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let keyShareBytes = try getKeyshareBytes()
        var keyshareSlice = keyShareBytes.to_mldsa_goslice()
        var h = vscore.Handle()
        let result = mldsa_keyshare_from_bytes(&keyshareSlice, &h)
        if result != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to create keyshare handle from bytes, \(result)")
        }

        defer {
            let freeResult = mldsa_keyshare_free(&h)
            if freeResult != MLDSA_LIB_OK {
                logger.error("fail to free keyshare \(String(describing: freeResult), privacy: .public)")
            }
        }

        let keyIDResult = mldsa_keyshare_key_id(h, &buf)
        if keyIDResult != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to get key id from keyshare: \(keyIDResult)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }

    func getDilithiumKeysignSetupMessage(message: String) throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let keyIdArr = try getDilithiumKeyshareID()
        var keyIdSlice = keyIdArr.to_mldsa_goslice()

        // create setup message and upload it to relay server
        let byteArray = DKLSHelper.arrayToBytes(parties: self.keysignCommittee)
        var ids = byteArray.to_mldsa_goslice()

        let decodedMsgData = Data(hexString: message)
        guard let decodedMsgData else {
            throw HelperError.runtimeError("fail to hex decoded the message to sign")
        }
        let msgArr = [UInt8](decodedMsgData)
        var msgSlice = msgArr.to_mldsa_goslice()
        let err: vscore.mldsa_error
        err = mldsa_sign_setupmsg_new(MLDSALevel.current, &keyIdSlice, nil, &msgSlice, &ids, &buf)
        if err != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to setup keysign message, mldsa error:\(err)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }

    func getOutboundMessageReceiver(handle: vscore.Handle, message: vscore.go_slice, idx: UInt32) -> [UInt8] {
        var buf_receiver = tss_buffer()
        defer {
            tss_buffer_free(&buf_receiver)
        }
        var mutableMessage = message
        let receiverResult = mldsa_sign_session_message_receiver(handle, &mutableMessage, idx, &buf_receiver)
        if receiverResult != MLDSA_LIB_OK {
            logger.error("fail to get receiver message,error: \(String(describing: receiverResult), privacy: .public)")
            return []
        }
        return Array(UnsafeBufferPointer(start: buf_receiver.ptr, count: Int(buf_receiver.len)))
    }

    func GetDilithiumOutboundMessage(handle: vscore.Handle) -> (vscore.mldsa_error, [UInt8]) {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_sign_session_output_message(handle, &buf)
        if result != MLDSA_LIB_OK {
            logger.error("fail to get outbound message: \(String(describing: result), privacy: .public)")
            return (result, [])
        }
        return (result, Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len))))
    }

    func processDilithiumOutboundMessage(handle: vscore.Handle) async throws {
        repeat {
            // Cooperative cancellation: the stage-level timeout in
            // KeysignViewModel cancels this task group on a stall. Without an
            // explicit check the C-backed loop runs to completion and the
            // orphaned ceremony broadcasts behind the user's back.
            try Task.checkCancellation()
            let (result, outboundMessage) = GetDilithiumOutboundMessage(handle: handle)
            if result != MLDSA_LIB_OK {
                logger.error("fail to get outbound message,\(String(describing: result), privacy: .public)")
            }
            if outboundMessage.isEmpty {
                return
            }
            let message = outboundMessage.to_mldsa_goslice()
            let encodedOutboundMessage = outboundMessage.toBase64()
            var receivers: [String] = []
            for i in 0..<self.keysignCommittee.count {
                let receiverArray = getOutboundMessageReceiver(handle: handle,
                                                               message: message,
                                                               idx: UInt32(i))

                if receiverArray.isEmpty {
                    break
                }
                receivers.append(String(bytes: receiverArray, encoding: .utf8)!)
            }
            // A body with no receivers was never sent; keep it that way rather
            // than handing the messenger an empty list.
            if receivers.isEmpty {
                continue
            }
            logger.debug("sending message from \(self.localPartyID, privacy: .public) to: \(receivers.joined(separator: ","), privacy: .public), content length:\(encodedOutboundMessage.count)")
            try await self.messenger?.send(self.localPartyID,
                                           to: receivers,
                                           body: encodedOutboundMessage,
                                           hardDeadline: ceremonyWatchdog.hardDeadline)
            try ceremonyWatchdog.checkHardDeadline()
        } while 1 > 0

    }

    func pullInboundMessages(handle: vscore.Handle, messageID: String) async throws -> Bool {
        guard let baseURL = URL(string: mediatorURL) else {
            throw HelperError.runtimeError("invalid mediator URL: \(mediatorURL)")
        }
        logger.debug("start pulling inbound messages for session \(self.sessionID), party \(self.localPartyID)")

        var isFinished = false
        ceremonyWatchdog.beginAttempt()
        repeat {
            // Cooperative cancellation: honour cancelAll() from the stage-level
            // timeout so a stalled poll stops instead of running to completion
            // and broadcasting an abandoned ceremony.
            try Task.checkCancellation()
            let budget = try ceremonyWatchdog.pollRequestBudget()
            let response: HTTPResponse<Data>
            do {
                response = try await httpClient.request(TssRelayAPI(
                    baseURL: baseURL,
                    endpoint: .pollInboundMessages(
                        sessionID: sessionID,
                        localPartyID: localPartyID,
                        messageID: messageID
                    ),
                    timeoutInterval: budget.timeoutInterval
                ))
            } catch HTTPError.timeout {
                throw budget.timeoutError
            } catch let HTTPError.statusCode(code, _) {
                throw HelperError.runtimeError("invalid status code: \(code)")
            }

            if !response.data.isEmpty {
                isFinished = try await processInboundMessage(handle: handle,
                                                             data: response.data,
                                                             messageID: messageID)
                if isFinished {
                    return true
                }
            } else {
                try await Task.sleep(for: .milliseconds(100))
            }

            try ceremonyWatchdog.checkExpired()
        } while !isFinished

        return false
    }

    func processInboundMessage(handle: vscore.Handle, data: Data, messageID: String) async throws -> Bool {
        let decoder = JSONDecoder()
        let msgs = try decoder.decode([Message].self, from: data)
        let sortedMsgs = msgs.sorted(by: { $0.sequence_no < $1.sequence_no })
        for msg in sortedMsgs {
            let key = "\(self.sessionID)-\(self.localPartyID)-\(messageID)-\(msg.hash)" as NSString
            if self.cache.object(forKey: key) != nil {
                logger.debug("message with key:\(key, privacy: .public) has been applied before")
                continue
            }
            logger.debug("Got message from: \(msg.from, privacy: .public), to: \(msg.to, privacy: .public), key:\(key, privacy: .public)")
            guard let decryptedBody = msg.body.aesDecryptGCM(key: self.encryptionKeyHex) else {
                throw HelperError.runtimeError("fail to decrypted message body")
            }

            // need to have a variable to save the array , otherwise mldsa function can't access the memory
            guard let decodedMsg = Data(base64Encoded: decryptedBody) else {
                throw HelperError.runtimeError("fail to decrypted inbound message")
            }

            let descryptedBodyArr = [UInt8](decodedMsg)

            var decryptedBodySlice = descryptedBodyArr.to_mldsa_goslice()
            var isFinished: Int32 = 0
            let result = mldsa_sign_session_input_message(handle, &decryptedBodySlice, &isFinished)
            if result != MLDSA_LIB_OK {
                throw HelperError.runtimeError("fail to apply message to mldsa,\(result)")
            }

            self.cache.setObject(NSObject(), forKey: key)
            try await deleteMessageFromServer(hash: msg.hash, messageID: messageID)
            try await self.processDilithiumOutboundMessage(handle: handle)
            try ceremonyWatchdog.checkHardDeadline()
            // local party keysign finished
            if isFinished != 0 {
                return true
            }
            ceremonyWatchdog.beginWaitingForPeer()
        }
        return false
    }

    func deleteMessageFromServer(hash: String, messageID: String) async throws {
        guard let baseURL = URL(string: mediatorURL) else {
            throw HelperError.runtimeError("invalid mediator URL: \(mediatorURL)")
        }
        _ = try await httpClient.request(TssRelayAPI(
            baseURL: baseURL,
            endpoint: .deleteMessage(
                sessionID: sessionID,
                localPartyID: localPartyID,
                hash: hash,
                messageID: messageID
            )
        ))
    }

    func DilithiumKeysignOneMessageWithRetry(attempt: UInt8, messageToSign: String) async throws {
        self.cache.removeAllObjects()
        let msgHash = Utils.getMessageBodyHash(msg: messageToSign)
        let localMessenger = DKLSMessenger(mediatorUrl: self.mediatorURL,
                                           sessionID: self.sessionID,
                                           messageID: msgHash,
                                           encryptionKeyHex: self.encryptionKeyHex)
        self.messenger = localMessenger
        do {
            var keysignSetupMsg: [UInt8]
            if self.isInitiateDevice && attempt == 0 {
                keysignSetupMsg = try getDilithiumKeysignSetupMessage(message: messageToSign)
                try await localMessenger.uploadSetupMessage(message: keysignSetupMsg.toBase64(), nil)
            } else {
                // download the setup message from relay server
                let strKeysignSetupMsg = try await localMessenger.downloadSetupMessageWithRetry(nil)
                keysignSetupMsg = Array(base64: strKeysignSetupMsg)
            }

            // Note: MLDSA library does not have mldsa_decode_message function
            // Trusting the setup message from initiator (as per plan)
            let finalSetupMsgArr = keysignSetupMsg
            var decodedSetupMsg = finalSetupMsgArr.to_mldsa_goslice()

            var handler = vscore.Handle()

            let localPartyIDArr = self.localPartyID.toArray()
            var localPartySlice = localPartyIDArr.to_mldsa_goslice()

            let keyShareBytes = try getKeyshareBytes()
            var keyshareSlice = keyShareBytes.to_mldsa_goslice()
            var keyshareHandle = vscore.Handle()
            let result = mldsa_keyshare_from_bytes(&keyshareSlice, &keyshareHandle)
            if result != MLDSA_LIB_OK {
                throw HelperError.runtimeError("fail to create keyshare handle from bytes, \(result)")
            }

            defer {
                mldsa_keyshare_free(&keyshareHandle)
            }
            let sessionResult = mldsa_sign_session_from_setup(MLDSALevel.current, &decodedSetupMsg,
                                                             &localPartySlice,
                                                             keyshareHandle,
                                                             &handler)
            if sessionResult != MLDSA_LIB_OK {
                throw HelperError.runtimeError("fail to create sign session from setup message,error:\(sessionResult)")
            }
            // free the handler
            defer {
                mldsa_sign_session_free(handler)
            }
            let h = handler

            try await processDilithiumOutboundMessage(handle: h)
            let isFinished = try await pullInboundMessages(handle: h, messageID: msgHash)
            if isFinished {
                try await processDilithiumOutboundMessage(handle: h)
                let sig = try dilithiumSignSessionFinish(handle: h)
                let resp = DilithiumKeysignResponse(
                    msg: messageToSign,
                    signature: sig.toHexString()
                )
                let keySignVerify = KeysignVerify(serverAddr: self.mediatorURL,
                                                  sessionID: self.sessionID)
                // Mark keysign complete with generic signature
                await markDilithiumKeysignComplete(keySignVerify: keySignVerify, message: msgHash, sig: resp)
                self.signatures[messageToSign] = resp
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch let error as RelaySendError {
            throw error
        } catch {
            // A cancellation is not a signing failure — never retry it,
            // propagate so the abandoned ceremony unwinds immediately.
            if error is CancellationError { throw error }
            logger.error("Failed to sign message (\(messageToSign, privacy: .public)), error: \(error.localizedDescription, privacy: .public)")
            if attempt < 3 {
                try await DilithiumKeysignOneMessageWithRetry(attempt: attempt+1, messageToSign: messageToSign)
            } else {
                throw error
            }
        }
    }

    func dilithiumSignSessionFinish(handle: vscore.Handle) throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_sign_session_finish(handle, &buf)
        if result != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to get keysign signature \(result)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }

    func markDilithiumKeysignComplete(keySignVerify: KeysignVerify, message: String, sig: DilithiumKeysignResponse) async {
        do {
            let jsonData = try sig.toJson()
            let header = ["message_id": message]
            _ = try await Utils.asyncPostRequest(urlString: keySignVerify.urlString, headers: header, body: jsonData)
        } catch {
            logger.error("Failed to send request to mediator, error:\(error.localizedDescription, privacy: .public)")
        }
    }

    func DilithiumKeysignWithRetry() async throws {
        for msg in self.messageToSign {
            try await DilithiumKeysignOneMessageWithRetry(attempt: 0, messageToSign: msg)
        }
    }

}
