#if canImport(UIKit)
import UIKit
import XCTest
@testable import WordPlusRealtimeUI

/// Emoji reactions on the call screen, as the web's realtime-ui draws them (reactions.tsx): the dock's Reactions where the
/// host's call has them, its menu of the emoji offered, a press sent with the menu kept open for another, and a reaction
/// shown on its sender's tile. Run on a simulator: `xcodebuild test -scheme WordPlusRealtime-Package -destination
/// 'platform=iOS Simulator,name=iPhone 16' -only-testing:WordPlusRealtimeUITests/ReactionsTests`.
@MainActor
final class ReactionsTests: XCTestCase {
    override func tearDown() {
        let engine = CallsEngine.shared
        engine.reactionsOffered = []
        engine.reactionsAny = false
        engine.onReaction = nil
        engine.reactionWaitMs = { 0 }
        super.tearDown()
    }

    private func more( in view: UIView ) -> UIButton? {
        all( view ).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "More Reactions" }
    }

    private func field( in view: UIView ) -> CallsEmojiField? {
        all( view ).lazy.compactMap { $0 as? CallsEmojiField }.first
    }

    private func person( _ id: Int, local: Bool = false ) -> CallsRoomParticipant {
        CallsRoomParticipant(
            identity: "user_\( id )", name: local ? "Me" : "Person \( id )", avatar: "", isLocal: local, video: nil, screen: nil,
            speaking: false, audioLevel: 0, muted: false, micMuted: false, handRaised: false, isPinned: false,
            canPublish: true, canAdmin: false, mode: "participant", lost: false
        )
    }

    private func screen( phase: String = "in_progress" ) -> CallsScreen {
        let screen = CallsScreen()
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect( x: 0, y: 0, width: 390, height: 844 )
        screen.show( name: "Group", avatar: "", video: true )
        screen.apply( state: [ "phase": phase, "type": "video", "group": true, "local": [ "muted": true, "camera": false ] ] )
        screen.setRoster( [ person( 1, local: true ), person( 2 ) ] )
        screen.view.layoutIfNeeded()
        return screen
    }

    private func all( _ view: UIView ) -> [ UIView ] {
        [ view ] + view.subviews.flatMap { all( $0 ) }
    }

    private func reactions( _ screen: CallsScreen ) -> CallsButton? {
        all( screen.view ).lazy.compactMap { $0 as? CallsButton }.first { $0.accessibilityLabel == "Reactions" }
    }

    private func menu( _ screen: CallsScreen ) -> CallsPopover? {
        screen.view.subviews.compactMap { $0 as? CallsPopover }.last
    }

    private func emoji( in view: UIView ) -> [ UIButton ] {
        all( view ).compactMap { $0 as? UIButton }.filter { $0.title( for: .normal ) != nil && $0.accessibilityLabel == $0.title( for: .normal ) }
    }

    func testNoReactionsWhereTheHostsCallHasNone() {
        // Emoji but no send, as a call that only watches.
        CallsEngine.shared.reactionsOffered = [ "👍" ]
        XCTAssertEqual( reactions( screen() )?.isHidden, true )

        // A send but no emoji.
        CallsEngine.shared.reactionsOffered = []
        CallsEngine.shared.onReaction = { _ in }
        XCTAssertEqual( reactions( screen() )?.isHidden, true )
    }

    func testTheDocksReactionsShowOnceTheCallIsUp() {
        CallsEngine.shared.reactionsOffered = [ "👍" ]
        CallsEngine.shared.onReaction = { _ in }

        XCTAssertEqual( reactions( screen( phase: "ringing_out" ) )?.isHidden, true )
        XCTAssertEqual( reactions( screen() )?.isHidden, false )
    }

    func testItsMenuOffersTheHostsEmojiInOrderAndSendsThePressedOneKeepingTheMenu() throws {
        var sent: [ String ] = []
        CallsEngine.shared.reactionsOffered = [ "👍", "❤️", "😂", "😮", "👏", "🎉", "🔥" ]
        CallsEngine.shared.onReaction = { sent.append( $0 ) }

        let screen = screen()
        let button = try XCTUnwrap( reactions( screen ) )

        button.action()
        screen.view.layoutIfNeeded()
        let opened = try XCTUnwrap( menu( screen ) )
        opened.layoutIfNeeded()
        XCTAssertTrue( button.isOn )

        let offered = emoji( in: opened )
        XCTAssertEqual( offered.compactMap { $0.title( for: .normal ) }, [ "👍", "❤️", "😂", "😮", "👏", "🎉", "🔥" ] )
        // Big enough for a thumb.
        for one in offered { XCTAssertGreaterThanOrEqual( one.bounds.height, 44 ) }

        offered[ 1 ].sendActions( for: .touchUpInside )
        offered[ 6 ].sendActions( for: .touchUpInside )
        XCTAssertEqual( sent, [ "❤️", "🔥" ] )
        XCTAssertTrue( menu( screen ) === opened, "the menu stays open for another" )

        // A second press on the button closes it (the menu fades out, and the button lets go at once).
        button.action()
        XCTAssertFalse( button.isOn )
    }

    func testMenuFollowsTheRemainingWaitEvenOnReopen() async throws {
        let engine = CallsEngine.shared
        var delay = 0
        engine.reactionsOffered = [ "👍", "👏" ]
        engine.reactionWaitMs = { delay }
        engine.onReaction = { _ in delay = 100 }
        let screen = screen()
        // A popover follows its anchor every frame and closes if the anchor has left the window.
        let window = UIWindow(frame: screen.view.bounds)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        screen.view.layoutIfNeeded()
        let button = try XCTUnwrap(reactions(screen))
        button.action()
        let offered = emoji(in: try XCTUnwrap(menu(screen)))
        XCTAssertEqual(offered.count, 2)
        offered[0].sendActions(for: .touchUpInside)
        XCTAssertTrue(offered.allSatisfy { !$0.isEnabled && $0.alpha < 1 })
        button.action()
        button.action()
        let reopened = emoji(in: try XCTUnwrap(menu(screen)))
        XCTAssertEqual(reopened.count, 2)
        XCTAssertTrue(reopened.allSatisfy { !$0.isEnabled })
        delay = 0
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNotNil(menu(screen))
        XCTAssertTrue(reopened.allSatisfy { $0.isEnabled && $0.alpha == 1 })
    }

    func testItsMenuIsTheEmojiAloneWithNoHead() throws {
        CallsEngine.shared.reactionsOffered = [ "👍", "❤️" ]
        CallsEngine.shared.onReaction = { _ in }

        let screen = screen()
        try XCTUnwrap( reactions( screen ) ).action()
        let opened = try XCTUnwrap( menu( screen ) )
        opened.layoutIfNeeded()

        let labels = all( opened ).compactMap { ( $0 as? UILabel )?.text }
        XCTAssertFalse( labels.contains( "Reactions" ), "no title over the emoji, as the web's row" )
        XCTAssertNil( more( in: opened ), "no More Reactions without Any Emoji" )
        XCTAssertTrue( all( opened ).contains { $0.accessibilityLabel == "Reactions" }, "VoiceOver still hears it by its name" )
    }

    func testTheEmojiAndMoreReactionsShareOneLineWhereTheyFit() throws {
        CallsEngine.shared.reactionsOffered = [ "👍", "❤️", "😂", "😮", "👏", "🎉" ]
        CallsEngine.shared.reactionsAny = true
        CallsEngine.shared.onReaction = { _ in }

        let screen = screen()
        try XCTUnwrap( reactions( screen ) ).action()
        let opened = try XCTUnwrap( menu( screen ) )
        opened.layoutIfNeeded()

        let buttons = emoji( in: opened ) + [ try XCTUnwrap( more( in: opened ) ) ]
        XCTAssertEqual( buttons.count, 7 )
        XCTAssertEqual( Set( buttons.map { $0.convert( $0.bounds, to: opened ).minY } ).count, 1, "seven on one line, as the web's" )

        // A phone too narrow for seven: even lines, More Reactions never alone on one.
        XCTAssertEqual( CallsPopover.emojiPerLine( 7, fitting: 6 ), 4 )
        XCTAssertEqual( CallsPopover.emojiPerLine( 13, fitting: 7 ), 7 )
        XCTAssertLessThanOrEqual( CallsPopover.emojiWidth( 7, stage: 320 ), 320 - 16 )
    }

    func testAnyEmojiSendsWhatIsTypedOnTheEmojiKeyboardKeepingIt() throws {
        var sent: [ String ] = []
        CallsEngine.shared.reactionsOffered = [ "👍" ]
        CallsEngine.shared.reactionsAny = true
        CallsEngine.shared.onReaction = { sent.append( $0 ) }

        let screen = screen()
        try XCTUnwrap( reactions( screen ) ).action()
        let opened = try XCTUnwrap( menu( screen ) )

        XCTAssertNotNil( more( in: opened ), "More Reactions after the emoji offered" )

        let typing = try XCTUnwrap( field( in: opened ) )
        typing.text = "🦄"
        typing.sendActions( for: .editingChanged )
        typing.text = "🍕🍔"
        typing.sendActions( for: .editingChanged )

        XCTAssertEqual( sent, [ "🦄", "🍕", "🍔" ], "each emoji typed goes, the host refusing what is not one" )
        XCTAssertEqual( typing.text, "", "emptied for the next" )
        XCTAssertTrue( menu( screen ) === opened, "the menu stays open for another" )
    }

    /// The page's web view is squeezed by the call's own keyboard too and measures the call's box again: that box is
    /// not where the call goes, and the call took the keys back to the page from it, which put the keyboard away.
    func testTheCallsOwnKeyboardKeepsTheCallWhereItWas() {
        let host = CallsScreenHost.shared
        defer { host.setTyping( false ); host.setFrame( nil ) }

        let whole = CGRect( x: 0, y: 0, width: 390, height: 844 )
        host.setFrame( whole )
        host.setTyping( true )
        host.setFrame( CGRect( x: 0, y: 0, width: 390, height: 480 ) )
        XCTAssertEqual( host.pageBox, whole, "the box measured under the keyboard is left" )

        host.setTyping( false )
        XCTAssertEqual( host.pageBox, whole, "the frame from before, until the page measures again" )
        host.setFrame( CGRect( x: 0, y: 100, width: 390, height: 300 ) )
        XCTAssertEqual( host.pageBox, CGRect( x: 0, y: 100, width: 390, height: 300 ) )

        host.setTyping( true )
        host.setFrame( nil )
        XCTAssertNil( host.pageBox, "the page taking the call away goes through" )
    }

    /// The call in a page's box, as the app shows it: More Reactions' keyboard comes up in the call's window, stays
    /// while the page measures the box again and the screen lays out, and goes with the menu, the keys back to the page.
    func testMoreReactionsKeepsItsKeyboardWhileThePageMovesTheCall() throws {
        let engine = CallsEngine.shared
        engine.reactionsOffered = [ "👍" ]
        engine.reactionsAny = true
        engine.onReaction = { _ in }

        let host = CallsScreenHost.shared
        host.present { screen in
            screen.show( name: "Group", avatar: "", video: true )
            screen.apply( state: [ "phase": "in_progress", "type": "video", "group": true, "local": [ "muted": true, "camera": false ] ] )
            screen.setRoster( [ self.person( 1, local: true ), self.person( 2 ) ] )
        }
        defer { host.dismiss() }

        try XCTSkipUnless( host.isShowing, "no window scene to put the call's window in" )

        let screen = try XCTUnwrap( host.screen )
        let call = try XCTUnwrap( screen.view.window )
        let scene = try XCTUnwrap( call.windowScene )
        let page = UIWindow( windowScene: scene )
        page.windowLevel = .normal
        page.isHidden = false
        defer { page.isHidden = true }

        let whole = scene.screen.bounds
        host.setFrame( whole )
        XCTAssertFalse( call.isKeyWindow, "a call in the page's box leaves the keys to the page" )

        screen.view.layoutIfNeeded()
        try XCTUnwrap( reactions( screen ) ).action()
        let opened = try XCTUnwrap( menu( screen ) )
        opened.layoutIfNeeded()
        try XCTUnwrap( more( in: opened ) ).sendActions( for: .touchUpInside )

        let typing = try XCTUnwrap( field( in: opened ) )
        XCTAssertTrue( typing.isFirstResponder )
        XCTAssertTrue( call.isKeyWindow )

        host.setFrame( CGRect( x: 0, y: 0, width: whole.width, height: whole.height * 0.55 ) )
        host.refreshFrame()
        screen.view.setNeedsLayout()
        screen.view.layoutIfNeeded()

        XCTAssertTrue( typing.isFirstResponder, "the keyboard stays" )
        XCTAssertTrue( call.isKeyWindow )
        XCTAssertEqual( call.frame, whole, "the call stays over the whole page" )

        opened.close()
        XCTAssertFalse( typing.isFirstResponder )
        XCTAssertFalse( call.isKeyWindow, "the keys back to the page, for its composer" )
    }

    /// A call between two has no roster, and the host draws it again on any change, the page moving its box included:
    /// the menu of its reactions stays open, More Reactions' keyboard with it. A room's menus still go with the room.
    func testACallBetweenTwoKeepsItsReactionsMenuWhenDrawnAgain() throws {
        CallsEngine.shared.reactionsOffered = [ "👍" ]
        CallsEngine.shared.reactionsAny = true
        CallsEngine.shared.onReaction = { _ in }

        let state: [ String: Any ] = [ "phase": "in_progress", "type": "video", "group": false, "local": [ "muted": true, "camera": false ] ]
        let screen = CallsScreen()
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect( x: 0, y: 0, width: 390, height: 844 )
        screen.show( name: "Person 2", avatar: "", video: true )
        screen.apply( state: state )
        screen.setRoster( [] )
        screen.view.layoutIfNeeded()

        let button = try XCTUnwrap( reactions( screen ) )
        button.action()
        let opened = try XCTUnwrap( menu( screen ) )

        screen.show( name: "Person 2", avatar: "", video: true )
        screen.apply( state: state )
        screen.setRoster( [] )

        XCTAssertTrue( button.isOn, "the menu is still open" )
        XCTAssertTrue( menu( screen ) === opened )

        // A room's menu, as a moderator's Host Controls, still goes when the room does: pressed again after, it opens
        // anew rather than closing the one that was open.
        let room = self.screen()
        let hostControls = {
            room.togglePopover( key: "room", anchor: { room.view }, side: .above, align: .stageEnd, width: 340, room: true ) {
                ( .plain( label: "Host Controls" ), [] )
            }
        }
        hostControls()
        let first = try XCTUnwrap( menu( room ) )
        room.setRoster( [] )
        hostControls()
        XCTAssertFalse( menu( room ) === first, "Host Controls closed with the room" )
    }

    func testAnyEmojiAloneStillPutsReactionsOnTheDock() throws {
        CallsEngine.shared.reactionsAny = true
        CallsEngine.shared.onReaction = { _ in }

        let screen = screen()
        let button = try XCTUnwrap( reactions( screen ) )
        XCTAssertEqual( button.isHidden, false )

        button.action()
        let opened = try XCTUnwrap( menu( screen ) )
        XCTAssertEqual( emoji( in: opened ).count, 0 )
        XCTAssertNotNil( more( in: opened ) )
    }

    func testHideReactionsClearsTheTileAndKeepsSending() throws {
        let engine = CallsEngine.shared
        engine.reactionsOffered = ["👍"]
        engine.onReaction = { _ in }
        defer { UserDefaults.standard.removeObject(forKey: engine.reactionPreferenceKey) }
        let view = screen()
        let window = UIWindow(frame: view.view.frame)
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.showReaction("🎉", from: "user_2", name: "Person 2")
        view.showDevices()
        view.view.layoutIfNeeded()
        let toggle = try XCTUnwrap(all(view.view).compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == "Hide Reactions" })
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        view.showReaction("👍", from: "me", name: "Me")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: engine.reactionPreferenceKey))
        XCTAssertFalse(all(view.view).compactMap { ($0 as? UILabel)?.text }.contains { $0 == "🎉" || $0 == "👍" })
        XCTAssertTrue(engine.offersReactions)
    }

    func testAReactionShowsOnItsSendersTile() {
        let screen = screen()

        screen.showReaction( "🎉", from: "user_2", name: "Person 2" )
        screen.showReaction( "👍", from: "me", name: "Me" )

        let shown = all( screen.view ).compactMap { $0 as? UILabel }.filter { !$0.isHidden && $0.text != nil }.compactMap( \.text )
        XCTAssertTrue( shown.contains( "🎉" ) )
        XCTAssertTrue( shown.contains( "👍" ) )
    }

    func testAReactionRisesWithItsSendersNameThirtyAtMost() throws {
        try XCTSkipIf( UIAccessibility.isReduceMotionEnabled, "with Reduce Motion they show on the tile alone" )

        let screen = screen()
        let window = UIWindow( frame: CGRect( x: 0, y: 0, width: 390, height: 844 ) )
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        screen.view.layoutIfNeeded()

        let rising = { self.all( screen.view ).compactMap { $0 as? UILabel }.filter { $0.text == "Someone Rising" }.count }

        screen.showReaction( "🎉", from: "user_2", name: "Someone Rising" )
        XCTAssertEqual( rising(), 1 )

        for _ in 0..<40 { screen.showReaction( "👍", from: "user_2", name: "Someone Rising" ) }
        XCTAssertEqual( rising(), 30, "the oldest go past thirty" )

        // Under the dock, which stays where a press reaches it.
        // The name in its pill, in the rising item, in the layer they rise in.
        let name = try XCTUnwrap( all( screen.view ).compactMap { $0 as? UILabel }.first { $0.text == "Someone Rising" } )
        let layer = try XCTUnwrap( name.superview?.superview?.superview )
        XCTAssertFalse( layer.isUserInteractionEnabled )
        let dock = try XCTUnwrap( screen.view.subviews.firstIndex { $0 is CallsDock } )
        XCTAssertLessThan( try XCTUnwrap( screen.view.subviews.firstIndex( of: layer ) ), dock )
    }
}
#endif
