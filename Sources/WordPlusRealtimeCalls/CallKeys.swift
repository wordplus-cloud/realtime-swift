import CryptoKit
import Foundation
import WordPlusRealtime

// Keys made on the phones, for an app whose own server must not be able to listen in. Without them every key of a call
// is made by the app's server (`callToken()`), which WordPlus Cloud never sees and the app's server does.
//
// The caller's phone draws a secret for each call, seals it for the person called with what the app has between the two,
// and gives it to its server as part of the call's `info`, which rings the other phone. That phone's `CallKeys` opens it.
// Both make the call's keys of it, and never use the ones the app's server handed out.

/// A call ringing this phone, as the app's own keys are asked about it.
public struct CallRing: Sendable {
    public let id: String
    /// The app's name for the call.
    public let call: String
    public let from: String
    /// Whom it rings, for a phone that is rung for several users (`RealtimeCalls.ring(for:)`). Nil for a phone with one
    /// user, and for a ring that came by a push, which doesn't say.
    public let user: String?
    public let type: CallType
    /// What the app's server said of the caller, opened: the sealed secret is wherever the app put it.
    public let info: JSONValue

    public init(id: String, call: String, from: String, user: String?, type: CallType, info: JSONValue) {
        self.id = id
        self.call = call
        self.from = from
        self.user = user
        self.type = type
        self.info = info
    }
}

/// What the app's own keys opened of a ring.
public struct OpenedRing: Sendable {
    /// Who calls, for the system's ring and the call screen. Nil keeps what the ring says itself.
    public var name: String?
    public var avatar: String?
    /// The secret the caller's phone made for this call. Nil when this phone can't open it: it still rings, and
    /// answering throws `no_key`.
    public var secret: Data?

    public init(name: String? = nil, avatar: String? = nil, secret: Data? = nil) {
        self.name = name
        self.avatar = avatar
        self.secret = secret
    }
}

/// Somebody in a call, as this phone knows them.
public struct KnownPerson: Sendable, Equatable {
    public var name: String?
    public var avatar: String?

    public init(name: String? = nil, avatar: String? = nil) {
        self.name = name
        self.avatar = avatar
    }
}

/// The app's part in calls whose keys only the phones in them have. Set once as the app launches (`RealtimeCalls.keys`), as
/// a push may wake the app closed.
///
/// With it set, no call starts, is answered or is joined on a key of the app's server, no signal that isn't sealed is taken,
/// and nothing sent into a group call unencrypted is played. `no_key` says a call has no secret of the phones'.
public protocol CallKeys: AnyObject, Sendable {
    /// Opens a ring. Asked before the system hears of a pushed one, which iOS wants at once, so it answers from what the
    /// phone holds; and again as the call is answered, should the key have come meanwhile.
    func open(_ ring: CallRing) -> OpenedRing?

    /// Who somebody in a group call is, by their user id, for an app whose server doesn't know its users' names. Nil keeps
    /// what the call says of them. Asked each time the people are read, so it answers from memory.
    func person(_ user: String, in call: String) -> KnownPerson?
}

public extension CallKeys {
    func person(_ user: String, in call: String) -> KnownPerson? { nil }
}

/// A call's keys, made of the secret the two phones share. The call and its two people are in them, so a secret sent again
/// for another call, or between others, makes other keys.
struct CallSecret {
    /// Shorter ones are refused: a secret is 32 random bytes.
    static let least = 32

    let signalKey: String
    let mediaKey: String

    init?(_ secret: Data, id: String, caller: String, callee: String) {
        guard secret.count >= Self.least else { return nil }
        signalKey = Self.key(secret, "signal", id, caller, callee)
        mediaKey = Self.key(secret, "media", id, caller, callee)
    }

    /// The key a group call's media is encrypted with, of the secret the phones in it share. The call's name is in it, so
    /// each call needs a name of its own, or a secret of its own.
    static func group(_ secret: Data, name: String) -> String? {
        secret.count >= least ? key(secret, "group", name) : nil
    }

    private static func key(_ secret: Data, _ parts: String...) -> String {
        // JSON keeps the parts apart, whatever an id holds.
        let info = (try? JSONValue.array(parts.map(JSONValue.string)).encoded()) ?? Data()
        let made = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data("wordplus-realtime phone call key v1".utf8),
            info: info,
            outputByteCount: 32
        )
        return made.withUnsafeBytes { Data($0) }.base64EncodedString()
    }
}
