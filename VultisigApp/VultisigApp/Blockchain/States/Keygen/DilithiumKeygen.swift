//
//  DilithiumKeygen.swift
//  VultisigApp
//
//  Created by Johnny Luo on 10/2/2026.
//

import Foundation
import vscore
import OSLog
import Mediator

struct DilithiumKeyshare {
    let PubKey: String
    let Keyshare: String
    let keyId: String
}

private let logger = Log.keygen.network

final class DilithiumKeygen {
    let vault: Vault
    let tssType: TssType
    let keygenCommittee: [String]
    let mediatorURL: String
    let sessionID: String
    let encryptionKeyHex: String
    let isInitiateDevice: Bool
    var messenger: DKLSMessenger
    let localPartyID: String
    var cache = NSCache<NSString, AnyObject>()
    var ceremonyWatchdog = CeremonyWatchdog()
    var setupMessage: [UInt8] = []
    var keyshare: DilithiumKeyshare?
    let MLDSA_LIB_OK: vscore.mldsa_error = .init(0)
    private let httpClient: HTTPClientProtocol

    init(vault: Vault,
         tssType: TssType,
         keygenCommittee: [String],
         mediatorURL: String,
         sessionID: String,
         encryptionKeyHex: String,
         isInitiateDevice: Bool,
         setupMessage: [UInt8],
         httpClient: HTTPClientProtocol = HTTPClient()
    ) {
        self.vault = vault
        self.tssType = tssType
        self.keygenCommittee = keygenCommittee
        self.mediatorURL = mediatorURL
        self.sessionID = sessionID
        self.encryptionKeyHex = encryptionKeyHex
        self.isInitiateDevice = isInitiateDevice
        self.httpClient = httpClient
        self.messenger = DKLSMessenger(mediatorUrl: self.mediatorURL, sessionID: self.sessionID, messageID: nil, encryptionKeyHex: self.encryptionKeyHex, httpClient: httpClient)
        self.localPartyID = vault.localPartyID
        self.setupMessage = setupMessage
    }

    func getKeyshare() -> DilithiumKeyshare? {
        return self.keyshare
    }

    private func getDilithiumSetupMessage() throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let threshold = DKLSHelper.getThreshod(input: self.keygenCommittee.count)
        let byteArray = DKLSHelper.arrayToBytes(parties: self.keygenCommittee)
        var ids = byteArray.to_mldsa_goslice()
        let err = mldsa_keygen_setupmsg_new(MLDSALevel.current, threshold, nil, &ids, &buf)
        if err != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to setup keygen message, mldsa error:\(err)")
        }
        self.setupMessage = Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
        return self.setupMessage
    }

    func GetDilithiumOutboundMessage(handle: vscore.Handle) -> (mldsa_error, [UInt8]) {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_keygen_session_output_message(handle, &buf)
        if result != MLDSA_LIB_OK {
            logger.error("fail to get outbound message: \(String(describing: result), privacy: .public)")
            return (result, [])
        }
        return (result, Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len))))
    }

    func getOutboundMessageReceiver(handle: vscore.Handle, message: vscore.go_slice, idx: UInt32) -> [UInt8] {
        var buf_receiver = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf_receiver)
        }
        var mutableMessage = message
        let receiverResult = mldsa_keygen_session_message_receiver(handle, &mutableMessage, idx, &buf_receiver)
        if receiverResult != MLDSA_LIB_OK {
            logger.error("fail to get receiver message,error: \(String(describing: receiverResult), privacy: .public)")
            return []
        }
        return Array(UnsafeBufferPointer(start: buf_receiver.ptr, count: Int(buf_receiver.len)))
    }

    func processDilithiumOutboundMessage(handle: vscore.Handle) async throws {
        repeat {
            let (result, outboundMessage) = GetDilithiumOutboundMessage(handle: handle)
            if result != MLDSA_LIB_OK {
                logger.error("fail to get outbound message,\(String(describing: result), privacy: .public)")
            }
            if outboundMessage.isEmpty {
                return
            }
            let message = outboundMessage.to_mldsa_goslice()
            let encodedOutboundMessage = Data(outboundMessage).base64EncodedString()
            var receivers: [String] = []
            for i in 0..<self.keygenCommittee.count {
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
            logger.debug("sending message from \(self.localPartyID, privacy: .public) to: \(receivers.joined(separator: ","), privacy: .public) , length:\(outboundMessage.count)")
            try await self.messenger.send(
                self.localPartyID,
                to: receivers,
                body: encodedOutboundMessage,
                hardDeadline: ceremonyWatchdog.hardDeadline
            )
            try ceremonyWatchdog.checkHardDeadline()
        } while 1 > 0
    }

    func pullInboundMessages(handle: vscore.Handle) async throws -> Bool {
        guard let baseURL = URL(string: mediatorURL) else {
            throw HelperError.runtimeError("invalid mediator URL: \(mediatorURL)")
        }
        logger.debug("start pulling inbound messages for session \(self.sessionID), party \(self.localPartyID)")

        var isFinished = false
        ceremonyWatchdog.beginAttempt()
        repeat {
            let budget = try ceremonyWatchdog.pollRequestBudget()
            let response: HTTPResponse<Data>
            do {
                response = try await httpClient.request(TssRelayAPI(
                    baseURL: baseURL,
                    endpoint: .pollInboundMessages(
                        sessionID: sessionID,
                        localPartyID: localPartyID,
                        messageID: messenger.messageID
                    ),
                    timeoutInterval: budget.timeoutInterval
                ))
            } catch HTTPError.timeout {
                throw budget.timeoutError
            } catch let HTTPError.statusCode(code, _) {
                throw HelperError.runtimeError("invalid status code: \(code)")
            }

            if !response.data.isEmpty {
                isFinished = try await processInboundMessage(handle: handle, data: response.data)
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

    func processInboundMessage(handle: vscore.Handle, data: Data) async throws -> Bool {
        if data.isEmpty {
            return false
        }
        let decoder = JSONDecoder()
        let msgs = try decoder.decode([Message].self, from: data)
        let sortedMsgs = msgs.sorted(by: { $0.sequence_no < $1.sequence_no })
        for msg in sortedMsgs {
            let key = "\(self.sessionID)-\(self.localPartyID)-\(msg.hash)" as NSString
            if self.cache.object(forKey: key) != nil {
                logger.debug("message with key:\(key, privacy: .public) has been applied before")
                continue
            }

            guard let decryptedBody = msg.body.aesDecryptGCM(key: self.encryptionKeyHex) else {
                throw HelperError.runtimeError("fail to decrypted message body")
            }
            guard let decodedMsg = Data(base64Encoded: decryptedBody) else {
                throw HelperError.runtimeError("fail to decrypted inbound message")
            }

            let descryptedBodyArr = [UInt8](decodedMsg)
            var decryptedBodySlice = descryptedBodyArr.to_mldsa_goslice()
            var isFinished: Int32 = 0
            let result = mldsa_keygen_session_input_message(handle, &decryptedBodySlice, &isFinished)

            if result != MLDSA_LIB_OK {
                throw HelperError.runtimeError("fail to apply message to mldsa,\(result)")
            } else {
                logger.debug("successfully applied inbound message to mldsa, isFinished:\(isFinished), hash:\(msg.hash, privacy: .public), from:\(msg.from, privacy: .public), to:\(msg.to, privacy: .public) , length:\(decodedMsg.count)")
            }
            self.cache.setObject(NSObject(), forKey: key)
            try await Task.sleep(for: .milliseconds(50))
            try await deleteMessageFromServer(hash: msg.hash)
            try await self.processDilithiumOutboundMessage(handle: handle)
            try ceremonyWatchdog.checkHardDeadline()
            if isFinished != 0 {
                return true
            }
            ceremonyWatchdog.beginWaitingForPeer()
        }
        return false
    }

    func deleteMessageFromServer(hash: String) async throws {
        guard let baseURL = URL(string: mediatorURL) else {
            throw HelperError.runtimeError("invalid mediator URL: \(mediatorURL)")
        }
        let timeout = try ceremonyWatchdog.hardRequestTimeout(maximum: TssRelayAPI.defaultTimeout)
        do {
            _ = try await httpClient.request(TssRelayAPI(
                baseURL: baseURL,
                endpoint: .deleteMessage(
                    sessionID: sessionID,
                    localPartyID: localPartyID,
                    hash: hash,
                    messageID: messenger.messageID
                ),
                timeoutInterval: timeout
            ))
        } catch HTTPError.timeout {
            try ceremonyWatchdog.checkHardDeadline()
            throw HTTPError.timeout
        }
    }

    func DilithiumKeygenWithRetry(attempt: UInt8) async throws {
        logger.debug("keygen committee: \(String(describing: self.keygenCommittee), privacy: .public)")
        self.cache.removeAllObjects()
        do {
            var keygenSetupMsg: [UInt8]
            var handler = vscore.Handle()
            if self.isInitiateDevice && attempt == 0 {
                keygenSetupMsg = try getDilithiumSetupMessage()
                self.setupMessage = keygenSetupMsg
                try await messenger.uploadSetupMessage(
                    message: Data(keygenSetupMsg).base64EncodedString(),
                    nil,
                    hardDeadline: ceremonyWatchdog.hardDeadline
                )
            } else {
                let strKeygenSetupMsg = try await messenger.downloadSetupMessageWithRetry(
                    nil,
                    hardDeadline: ceremonyWatchdog.hardDeadline
                )
                keygenSetupMsg = Array(base64: strKeygenSetupMsg)
                self.setupMessage = keygenSetupMsg
            }
            var decodedSetupMsg = keygenSetupMsg.to_mldsa_goslice()

            let localPartyIDArr = self.localPartyID.toArray()
            var localPartySlice = localPartyIDArr.to_mldsa_goslice()
            let result = mldsa_keygen_session_from_setup(MLDSALevel.current, &decodedSetupMsg, &localPartySlice, &handler)
            if result != MLDSA_LIB_OK {
                throw HelperError.runtimeError("fail to create session from setup message,error:\(result)")
            }

            defer {
                let sessionFreeResult = mldsa_keygen_session_free(handler)
                if sessionFreeResult != MLDSA_LIB_OK {
                    logger.error("fail to free keygen session \(String(describing: sessionFreeResult), privacy: .public)")
                }
            }
            let h = handler
            try await processDilithiumOutboundMessage(handle: h)
            let isFinished = try await pullInboundMessages(handle: h)
            if isFinished {
                try await processDilithiumOutboundMessage(handle: h)
                var keyshareHandler = vscore.Handle()
                let keyShareResult = mldsa_keygen_session_finish(handler, &keyshareHandler)
                if keyShareResult != MLDSA_LIB_OK {
                    throw HelperError.runtimeError("fail to get keyshare,\(keyShareResult)")
                }
                defer {
                    var keyshareHandlerPtr = keyshareHandler
                    let freeResult = mldsa_keyshare_free(&keyshareHandlerPtr)
                    if freeResult != MLDSA_LIB_OK {
                        logger.error("fail to free keyshare \(String(describing: freeResult), privacy: .public)")
                    }
                }
                let keyshareBytes = try getKeyshareBytes(handle: keyshareHandler)
                let publicKeyBytes = try getPublicKeyBytes(handle: keyshareHandler)
                let keyIdBytes = try getKeyId(handle: keyshareHandler)
                self.keyshare = DilithiumKeyshare(PubKey: publicKeyBytes.toHexString(),
                                                  Keyshare: keyshareBytes.toBase64(),
                                                  keyId: keyIdBytes.toHexString())
                logger.debug("publicKey:\(publicKeyBytes.toHexString(), privacy: .public)")
                logger.debug("keyId: \(keyIdBytes.toHexString(), privacy: .public)")
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch CeremonyTimeoutError.overallDeadlineExceeded {
            throw CeremonyTimeoutError.overallDeadlineExceeded
        } catch let error as RelaySendError {
            throw error
        } catch {
            logger.error("Failed to generate key, error: \(error.localizedDescription, privacy: .public)")
            if attempt < 3 {
                logger.warning("keygen retry, attemp: \(attempt)")
                try await DilithiumKeygenWithRetry(attempt: attempt + 1)
            } else {
                throw error
            }
        }
    }

    func getKeyshareBytes(handle: vscore.Handle) throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_keyshare_to_bytes(handle, &buf)
        if result != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to get keyshare from handler, \(result)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }

    func getPublicKeyBytes(handle: vscore.Handle) throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_keyshare_public_key(handle, &buf)
        if result != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to get public key from handler, \(result)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }

    func getKeyId(handle: vscore.Handle) throws -> [UInt8] {
        var buf = vscore.tss_buffer()
        defer {
            vscore.tss_buffer_free(&buf)
        }
        let result = mldsa_keyshare_key_id(handle, &buf)
        if result != MLDSA_LIB_OK {
            throw HelperError.runtimeError("fail to get key ID from handler, \(result)")
        }
        return Array(UnsafeBufferPointer(start: buf.ptr, count: Int(buf.len)))
    }
}
