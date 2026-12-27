import Foundation
@testable import LiveKit
import XCTest
@testable @_spi(WordPlusModules) import WordPlusRealtime
@testable @_spi(WordPlusUI) import WordPlusRealtimeCalls

/// The app's own keys, in place of an app's Keychain: a ring's secret is in its info in the clear here, which an app seals.
private final class HeldKeys: CallKeys, @unchecked Sendable {
    var names: [String: String] = [:]
    private(set) var asked: [CallRing] = []

    func person(_ user: String, in call: String) -> KnownPerson? {
        names[user].map { KnownPerson(name: $0) }
    }

    func open(_ ring: CallRing) -> OpenedRing? {
        asked.append(ring)
        return OpenedRing(name: names[ring.from], secret: ring.info["for_us"]?.string.flatMap { Data(base64Encoded: $0) })
    }
}

/// A relay with one side of a call on it, whose other side is the test's: what it sends, and what it is told.
private final class OneSideRelay: CallTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((JSONValue) -> Void)?
    private var session = ""
    private var _bodies: [JSONValue] = []

    var connected: Bool { true }
    /// The body of each signal this side sent.
    var bodies: [JSONValue] { lock.withLock { _bodies } }

    func send(_ payload: JSONValue, ack: ((JSONValue?) -> Void)?) {
        if payload["op"]?.string == "signal", let body = payload["body"] { lock.withLock { _bodies.append(body) } }
        DispatchQueue.main.async {
            guard payload["op"]?.string == "join" else { ack?(["ok": true]); return }
            ack?(["ok": true, "mode": "p2p", "ordered": true, "generation": 1, "ice_servers": [], "role": "polite", "peer": ["user_id": "34", "present": true], "replay": []])
            self.tell(["op": "ready", "generation": 1, "peer": ["user_id": "34"]])
        }
    }

    func listen(callId: String, session: String, _ handler: @escaping (JSONValue) -> Void) -> () -> Void {
        lock.withLock { self.handler = handler; self.session = session }
        return { [weak self] in self?.lock.withLock { self?.handler = nil } }
    }

    func onReconnect(_ listener: @escaping () -> Void) -> () -> Void { {} }

    func tell(_ message: JSONValue) {
        let handler = lock.withLock { self.handler }
        handler?(message)
    }
}

final class CallKeysTests: XCTestCase {
    private let secret = Data((0..<32).map { UInt8($0) })
    private var keys: HeldKeys!

    override func setUp() {
        super.setUp()
        CallPermissions.answerAsked = { _ in false }
        keys = HeldKeys()
    }

    override func tearDown() {
        RealtimeCalls.keys = nil
        CallPermissions.answerAsked = nil
        super.tearDown()
    }

    @MainActor
    private func until(_ timeout: TimeInterval = 20, _ done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// A token as `callToken()` makes one, with keys of the server's own in it.
    private func token(id: String = "call-1", from: String = "ann", to: String = "ben") -> String {
        let made: JSONValue = [
            "token": "t", "exp": 4_000_000_000, "call": "call:1", "id": .string(id), "to": .string(to), "type": "audio",
            "key": "the server's", "media_key": "the server's", "pair": [.string(from), .string(to)], "member": "m",
        ]
        return base64URL(made.jsonString())
    }

    private func base64URL(_ text: String) -> String {
        Data(text.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // MARK: - The keys

    func testBothPhonesMakeTheSameKeysAndAnotherCallOthers() throws {
        let one = try XCTUnwrap(CallSecret(secret, id: "call-1", caller: "ann", callee: "ben"))
        let same = try XCTUnwrap(CallSecret(secret, id: "call-1", caller: "ann", callee: "ben"))
        XCTAssertEqual(one.signalKey, same.signalKey)
        XCTAssertEqual(one.mediaKey, same.mediaKey)
        XCTAssertNotEqual(one.signalKey, one.mediaKey)

        // The same secret sent again for another call, or turned round, or between others.
        for (id, caller, callee) in [("call-2", "ann", "ben"), ("call-1", "ben", "ann"), ("call-1", "ann", "cara"), ("call-1", "an", "nben")] {
            let other = try XCTUnwrap(CallSecret(secret, id: id, caller: caller, callee: callee))
            XCTAssertNotEqual(other.signalKey, one.signalKey, "\(id) \(caller) \(callee)")
            XCTAssertNotEqual(other.mediaKey, one.mediaKey, "\(id) \(caller) \(callee)")
        }
        XCTAssertNil(CallSecret(secret.dropLast(), id: "call-1", caller: "ann", callee: "ben"), "too short to be one")
    }

    @MainActor
    func testNothingStartsOnAKeyOfTheServer() async {
        RealtimeCalls.keys = keys
        let (rt, _, route) = standInCalls()
        await XCTAssertThrowsCode("no_key") { _ = try await rt.startCall(self.token()) }
        await XCTAssertThrowsCode("no_key") { _ = try await rt.calls.startCall(self.token(), secret: Data(count: 8)) }
        await XCTAssertThrowsCode("no_key") { _ = try await rt.calls.start("call:1", to: "ben") }
        await XCTAssertThrowsCode("no_key") { _ = try await rt.calls.group("meeting:7") }
        await XCTAssertThrowsCode("no_key") { _ = try await rt.joinGroupCall(self.groupToken()) }
        await XCTAssertThrowsCode("no_key") { _ = try await rt.calls.joinGroupCall(self.groupToken(), secret: Data(count: 31)) }
        XCTAssertEqual(route.bodies.count, 0, "the server is not even asked")
    }

    @MainActor
    func testARingThisPhoneCantOpenIsNotAnswered() async {
        RealtimeCalls.keys = keys
        let (rt, _, route) = standInCalls()
        let ring = IncomingCall(owner: rt.calls, message: ["id": "call-1", "call": "call:1", "from": "ann", "type": "audio"], info: ["_ring": "proof"], user: "ben")
        await XCTAssertThrowsCode("no_key") { _ = try await ring.accept() }
        XCTAssertEqual(route.bodies.count, 0)
    }

    /// The whole of it: a secret given at the start and opened from the ring makes a call between two phones, whose keys
    /// are not the server's.
    @MainActor
    func testACallOnThePhonesOwnKeysConnects() async throws {
        let relay = LoopRelay(callId: "call-1", caller: "ann", callee: "ben")
        let ann = standInCalls().rt, ben = standInCalls().rt
        let made = try XCTUnwrap(CallSecret(secret, id: "call-1", caller: "ann", callee: "ben"))
        let grant: [String: Any] = ["key": made.signalKey, "media_key": made.mediaKey]
        let calling = Call(owner: ann.calls, id: "call-1", name: "call:1", type: .audio, role: .caller, peer: "ben", peerInfo: .null, request: [:], grant: grant, transport: relay.caller, ownKeys: true)
        try await calling.begin()
        let answering = Call(owner: ben.calls, id: "call-1", name: "call:1", type: .audio, role: .callee, peer: "ann", peerInfo: .null, request: [:], grant: grant, transport: relay.callee, ownKeys: true)
        try await answering.begin()
        await until { calling.state == .connected && answering.state == .connected }
        XCTAssertEqual(calling.state, .connected)
        XCTAssertEqual(answering.state, .connected)
        XCTAssertTrue(relay.caller.ops.filter { $0["op"]?.string == "signal" }.allSatisfy { $0["body"]?["sealed"] == 1 })
        await XCTAssertThrowsCode("not_supported") { _ = try await calling.add("cara") }
        calling.end()
        answering.end()
    }

    /// Whoever carries the signals puts an offer of their own in, unsealed. On the server's keys it is still taken, for
    /// clients from before the seal; on the phones' own it is not, or the relay could be the other side.
    @MainActor
    func testAnOfferThatIsNotSealedIsRefusedOnThePhonesOwnKeys() async throws {
        // A real offer, as another engine makes one.
        let relay = LoopRelay(callId: "call-0", caller: "ann", callee: "ben")
        let ann = standInCalls().rt
        let offering = Call(owner: ann.calls, id: "call-0", name: "call:0", type: .audio, role: .caller, peer: "ben", peerInfo: .null, request: [:], grant: ["key": "k"], transport: relay.caller)
        try await offering.begin()
        _ = try await standInCalls().rt.calls.call(over: relay.callee, id: "call-0", role: .callee, peer: "ann", type: .audio, signalKey: "k")
        let cipher = try XCTUnwrap(CallCipher(secret: "k"))
        func offers() -> [[String: Any]] {
            relay.caller.ops.compactMap { $0["body"]?.anyValue as? [String: Any] }.compactMap(cipher.open).filter { $0["sdp"] != nil || $0["description"] != nil }
        }
        await until { !offers().isEmpty }
        let offer = JSONValue.from(any: try XCTUnwrap(offers().first))
        offering.end()

        for own in [false, true] {
            let middle = OneSideRelay()
            let ben = standInCalls().rt
            let answering = Call(owner: ben.calls, id: "call-1", name: "call:1", type: .audio, role: .callee, peer: "ann", peerInfo: .null, request: [:], grant: ["key": "k2"], transport: middle, ownKeys: own)
            try await answering.begin()
            await until(3) { !middle.bodies.isEmpty }
            let answered: () -> Bool = {
                let mine = CallCipher(secret: "k2")!
                return middle.bodies.compactMap { $0.anyValue as? [String: Any] }.compactMap(mine.open).contains { ($0["kind"] as? String) == "answer" || (($0["description"] as? [String: Any])?["type"] as? String) == "answer" }
            }
            middle.tell(["op": "signal", "id": "1-0", "generation": 1, "body": offer])
            await until(4) { answered() }
            XCTAssertEqual(answered(), !own, own ? "the phones' own keys: refused" : "the server's keys: taken, as before")
            answering.end()
        }
    }

    // MARK: - A group call

    /// A token as `groupCallToken()` makes one, with a key of the server's own in it.
    private func groupToken(_ name: String = "family:1", user: String = "ben") -> String {
        let made: JSONValue = ["token": "t", "exp": 4_000_000_000, "room": .string(name), "type": "audio", "user": .string(user), "media_key": "the server's"]
        return base64URL(made.jsonString())
    }

    func testAGroupCallsKeyIsOfItsSecretAndItsName() throws {
        let key = try XCTUnwrap(CallSecret.group(secret, name: "family:1"))
        XCTAssertEqual(key, CallSecret.group(secret, name: "family:1"))
        XCTAssertNotEqual(key, CallSecret.group(secret, name: "family:2"))
        let two = try XCTUnwrap(CallSecret(secret, id: "family:1", caller: "", callee: ""))
        XCTAssertNotEqual(key, two.mediaKey)
        XCTAssertNil(CallSecret.group(secret.dropLast(), name: "family:1"))
    }

    @MainActor
    func testAGroupCallIsJoinedOnThePhonesOwnKey() async throws {
        RealtimeCalls.keys = keys
        let (rt, socket, route) = standInCalls()
        socket.answer = { _, _ in ["ok": true, "server": "wss://nowhere.invalid", "token": "place-token"] }
        rt.calls.ring(for: ["ben"])
        let group = try await rt.calls.joinGroupCall(groupToken(), secret: secret)
        XCTAssertTrue(group.encrypted)
        XCTAssertEqual(group.usedKey, CallSecret.group(secret, name: "family:1"))
        XCTAssertEqual(route.bodies.count, 0, "the token is all the server has to say")
        group.leave()

        // Without keys of the app's own, the server's, as before.
        RealtimeCalls.keys = nil
        let before = try await rt.joinGroupCall(groupToken())
        XCTAssertEqual(before.usedKey, "the server's")
        before.leave()
    }

    /// The media server says of each track whether it is encrypted, and marks frames of its own to be played as they are.
    func testNothingUnencryptedIsPlayedOnThePhonesOwnKey() {
        XCTAssertFalse(GroupCall.plays(.none, ownKeys: true))
        XCTAssertTrue(GroupCall.plays(.gcm, ownKeys: true))
        XCTAssertTrue(GroupCall.plays(.none, ownKeys: false), "as before, on the server's key")

        let strict = GroupCall.keyProvider("k", strict: true).options
        XCTAssertTrue(strict.uncryptedMagicBytes.isEmpty)
        XCTAssertTrue(strict.discardFrameWhenCryptorNotReady)
        XCTAssertTrue(strict.sharedKey)
        XCTAssertEqual(GroupCall.keyProvider("k", strict: false).options, KeyProviderOptions(sharedKey: true), "the web's defaults")
    }

    func testTheAppsOwnKeysNameThePeopleOfAGroupCall() throws {
        keys.names = ["ben": "Ben"]
        RealtimeCalls.keys = keys
        let rt = standInCalls().rt
        let call = GroupCall(owner: rt.calls, name: "family:1", link: nil, key: "k", microphone: false, camera: false, ownKeys: true)
        call.liveKitRoom.localParticipant._state.mutate {
            $0.identity = Participant.Identity(from: "user_ben")
            $0.permissions = ParticipantPermissions(canSubscribe: true, canPublish: true)
        }
        XCTAssertEqual(call.me?.info["name"]?.string, "Ben", "the server said nothing of them")
        withExtendedLifetime(rt) {}
    }

    // MARK: - Who calls

    func testTheAppsOwnKeysNameTheCallerOfAPushAndOfARing() throws {
        keys.names = ["ann": "Mum"]
        RealtimeCalls.keys = keys
        let pushed = try XCTUnwrap(PushRing(["wp": ["v": 1, "op": "incoming", "id": "call-1", "call": "call:1", "from": "ann", "type": "audio"]]))
        XCTAssertEqual(SystemCalls.callerName(pushed, keys: []), "Mum", "with no day key here, and no info")

        let rt = standInCalls().rt
        let ring = IncomingCall(owner: rt.calls, message: ["id": "call-1", "call": "call:1", "from": "ann", "type": "audio"], info: ["name": "somebody", "for_us": "AA==", "_ring": "proof"], user: "ben")
        XCTAssertEqual(ring.info["name"]?.string, "Mum")
        XCTAssertEqual(ring.info["for_us"]?.string, "AA==")
        XCTAssertNil(ring.info["_ring"])
        XCTAssertNil(keys.asked.last?.info["_ring"], "the proof is the calls route's alone")
        XCTAssertEqual(keys.asked.last?.user, "ben")
    }

    // MARK: - A phone rung for several

    /// What the socket stand-in was asked of `event`, once there are `count` of them.
    @MainActor
    private func asked(_ socket: CallsSocket, _ event: String, _ count: Int) async -> [JSONValue] {
        await until(5) { socket.asked(event).count >= count }
        return socket.asked(event)
    }

    @MainActor
    func testAPhoneIsRungForEachOfItsUsersOnOneConnection() async throws {
        let rt = Realtime(RealtimeOptions(app: "app_test", endpoint: URL(string: "https://shop.example/api/realtime")!))
        let socket = CallsSocket(rt)
        let route = CallsRouteAsked()
        rt.socketAsked = socket
        rt.calls.connectedAsked = true
        rt.calls.routeAsked = { body in
            route.add(body)
            return (200, ["token": .string("line of " + (body["as"]?.string ?? "nobody")), "exp": 4_000_000_000])
        }
        rt.calls.ring(for: ["ben-at-home", "ben-at-work", "ben-at-home"])
        // Asked as the connection comes up and as the app says whom: the same lines, held once each.
        let lines = await asked(socket, "line", 2)
        XCTAssertEqual(Set(lines.compactMap { $0["token"]?.string }), ["line of ben-at-home", "line of ben-at-work"])
        XCTAssertEqual(Set(lines.compactMap { $0["tab"]?.string }).count, 2, "the realtime server keeps one line for each tab")
        XCTAssertTrue(lines.allSatisfy { ($0["tab"]?.string ?? "").range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil })
        XCTAssertTrue(route.bodies.allSatisfy { $0["line"] == true && $0["as"]?.string != nil }, "each is asked for by itself")

        // A call for one of them, declined on their line.
        var rings: [IncomingCall] = []
        rt.calls.onIncoming { rings.append($0) }
        await mainSettled()
        rt.calls.onLine(["op": "incoming", "user": "ben-at-work", "id": "call-1", "call": "call:1", "from": "ann", "type": "audio"], info: .null)
        rt.calls.onLine(["op": "incoming", "user": "someone-else", "id": "call-2", "call": "call:2", "from": "ann", "type": "audio"], info: .null)
        await until(5) { !rings.isEmpty }
        XCTAssertEqual(rings.map(\.id), ["call-1"])
        XCTAssertEqual(rings.first?.user, "ben-at-work")
        try await rings.first?.decline()
        let work = lines.first { $0["token"]?.string == "line of ben-at-work" }
        XCTAssertEqual(socket.asked("decline").first?["tab"], work?["tab"])

        // One gone: its line is let go, and the other stays as it is.
        rt.calls.ring(for: ["ben-at-home"])
        let gone = await asked(socket, "unline", 1)
        XCTAssertEqual(gone.map { $0["tab"] }, [work?["tab"]])
        await XCTAssertThrowsCode("forbidden") { _ = try await rt.startCall(self.token(from: "ben-at-work", to: "ann")) }
    }

    @MainActor
    func testAnswersAndCallsSayWhoseTheyAre() async throws {
        RealtimeCalls.keys = keys
        let (rt, socket, route) = standInCalls()
        socket.answer = { event, _ in event == "call" ? ["ok": true, "role": "polite"] : ["ok": true] }
        rt.calls.ring(for: ["ben", "ben-at-work"])
        let info: JSONValue = ["for_us": .string(secret.base64EncodedString()), "_ring": "proof"]
        let ring = IncomingCall(owner: rt.calls, message: ["id": "call-1", "call": "call:1", "from": "ann", "type": "audio"], info: info, user: "ben")
        guard case let .call(call) = try await ring.accept() else { return XCTFail("a call") }
        XCTAssertEqual(route.bodies.first?["as"]?.string, "ben")
        XCTAssertEqual(route.bodies.first?["ring"]?.string, "proof")
        call.end()

        let calling = try await rt.calls.startCall(token(id: "call-3", from: "ben-at-work", to: "ann"), secret: secret)
        XCTAssertEqual(calling.request["as"] as? String, "ben-at-work", "its token is renewed as the same user")
        calling.end()
    }

    func testAPhoneIsAnotherDeviceForEachOfItsUsers() {
        XCTAssertEqual(SystemCalls.device(for: ""), SystemCalls.device, "one user: the install, as before")
        let home = SystemCalls.device(for: "ben-at-home"), work = SystemCalls.device(for: "ben-at-work")
        XCTAssertNotEqual(home, work)
        XCTAssertNotNil(home.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression))
        XCTAssertFalse(home.contains("ben"))
    }
}
