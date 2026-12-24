// LARES  |  Copyright (c) 2026 Yannie D. Forest. All rights reserved.
// NO LICENCE IS GRANTED. See LICENCE.txt.
//
// The security chip of an iPhone, an iPad or a Mac (the Secure Enclave), for the
// two things Lares asks of it (from 0.15): to seal a few bytes, and to open them
// again on this device alone. The same file is in the iPhone and iPad app and in
// the Mac app.
//
// How: for each sealing the chip makes a private key of its own (P-256), which
// never leaves it. What comes out is Apple's encrypted form of that key, of use
// to the same chip only. A second key, made here and thrown away, agrees with it
// on a secret; that secret, through HKDF, seals the bytes with AES-GCM. To open
// them the chip itself must agree again, and where the key was made so, it does
// that only once it has seen the person's face or finger, or been given the
// device's code. The chip enforces this, not Lares.
//
// Nothing is kept here: what was sealed goes back to the page, which keeps it
// with the person's record. Everything used is Apple's own (CryptoKit, Security,
// LocalAuthentication), and none of it needs a permission from Apple.

import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum Enclave {
    /// How the chip asks before it opens: not at all, by the device's code, or by the face or finger enrolled now.
    enum Way: UInt8 { case quiet = 0, code = 1, own = 2 }

    /// A reason the page can put into words.
    struct Why: Error {
        let code: String
        init(_ code: String) { self.code = code }
    }

    private static let mark = Data("lares-store 1".utf8)

    /// What the chip is told of a key when it makes it. "own": the face or the fingers enrolled at that moment, and no
    /// others: when one is added, or Face ID is set up anew, the key is of no more use, and the device's code does not
    /// take its place.
    static func rule(_ way: Way) throws -> SecAccessControl {
        let flags: SecAccessControlCreateFlags
        switch way {
        case .quiet: flags = [.privateKeyUsage]
        case .code: flags = [.privateKeyUsage, .devicePasscode]
        case .own: flags = [.privateKeyUsage, .biometryCurrentSet]
        }
        var when = way == .quiet ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #if targetEnvironment(simulator)
        // a simulated iPhone has no code, and Apple keeps nothing of that class on a device without one. No real device has this line
        when = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        guard let rule = SecAccessControlCreateWithFlags(nil, when, flags, nil) else { throw Why("odd") }
        return rule
    }

    private static func key(_ secret: SharedSecret, _ chip: P256.KeyAgreement.PublicKey, _ once: P256.KeyAgreement.PublicKey) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: mark + chip.x963Representation + once.x963Representation, outputByteCount: 32)
    }

    /// version (1), way (1), length of the chip's own form (2), that form, the open half of the key made once (65), the sealed bytes
    static func seal(_ bytes: Data, _ way: Way) throws -> Data {
        guard SecureEnclave.isAvailable else { throw Why("off") }
        let chip = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: rule(way))
        let once = P256.KeyAgreement.PrivateKey()
        let k = key(try once.sharedSecretFromKeyAgreement(with: chip.publicKey), chip.publicKey, once.publicKey)
        let form = chip.dataRepresentation
        guard form.count < 65536, let sealed = try AES.GCM.seal(bytes, using: k, authenticating: mark + [way.rawValue]).combined else { throw Why("odd") }
        return Data([1, way.rawValue, UInt8(form.count >> 8), UInt8(form.count & 255)]) + form + once.publicKey.x963Representation + sealed
    }

    static func way(of blob: Data) throws -> Way {
        let b = [UInt8](blob.prefix(2))
        guard b.count == 2, b[0] == 1, let way = Way(rawValue: b[1]) else { throw Why("odd") }
        return way
    }

    static func open(_ blob: Data, _ asked: LAContext?) throws -> Data {
        guard SecureEnclave.isAvailable else { throw Why("off") }
        let b = [UInt8](blob), way = try Enclave.way(of: blob)
        guard b.count > 4 + 65 + 28 else { throw Why("odd") }
        let n = Int(b[2]) << 8 | Int(b[3])
        guard b.count > 4 + n + 65 + 28 else { throw Why("odd") }
        let form = Data(b[4..<(4 + n)]), once = Data(b[(4 + n)..<(4 + n + 65)]), sealed = Data(b[(4 + n + 65)...])
        let open = try P256.KeyAgreement.PublicKey(x963Representation: once)
        let chip = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: form, authenticationContext: asked)
        let k = key(try chip.sharedSecretFromKeyAgreement(with: open), chip.publicKey, open)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: k, authenticating: mark + [way.rawValue])
    }

    /// Whether the chip is there and does what Lares asks of it: tried once, for some computers have none, and one that
    /// is there may still refuse.
    static let works: Bool = {
        let bytes = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        guard let blob = try? seal(bytes, .quiet), let back = try? open(blob, nil) else { return false }
        return back == bytes
    }()
}
