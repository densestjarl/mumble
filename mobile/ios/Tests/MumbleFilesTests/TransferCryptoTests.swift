// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import Testing
@testable import MumbleFiles

@Suite("Native file library bindings")
struct TransferCryptoTests {
    @Test func signaturesUseDesktopContexts() throws {
        let identity = try TransferIdentity()
        let message = Suite.digest(Data("test".utf8))
        let signature = try identity.sign(message, context: .handshake)
        try TransferIdentity.verify(signature, hash: message, context: .handshake, key: identity.publicKey)
        #expect(throws: TransferError.invalid) {
            try TransferIdentity.verify(signature, hash: message, context: .manifest, key: identity.publicKey)
        }
        _ = try TransferIdentity(publicKey: identity.publicKey, secret: identity.secret)
    }

    @Test func ephemeralKeyExchange() throws {
        let receiver = try EphemeralKEM()
        let (cipher, shared) = try EphemeralKEM.encapsulate(to: receiver.publicKey)
        let unwrapped = try receiver.decapsulate(cipher)
        let matches = shared == unwrapped
        #expect(matches)
        #expect(throws: TransferError.invalid) { try receiver.decapsulate(cipher.dropLast()) }
    }
}
