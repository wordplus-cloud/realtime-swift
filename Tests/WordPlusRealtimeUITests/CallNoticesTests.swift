#if canImport(UIKit)
import UIKit
import XCTest
import WordPlusRealtimeCalls
@testable import WordPlusRealtimeUI

/// What the SDK's call screen says of a group call that goes on, and what its dock leaves out. Run on a simulator, as
/// PiecesTests.
@MainActor
final class CallNoticesTests: XCTestCase {
    func testTheCallsWordsForWhatCouldNotGoOut() {
        XCTAssertEqual( CallScreen.failure( GroupCallFailure( code: "publish_failed", source: "camera" ) ), "Your camera could not be sent." )
        XCTAssertEqual( CallScreen.failure( GroupCallFailure( code: "publish_failed", source: "microphone" ) ), "Your microphone could not be sent." )
        XCTAssertEqual( CallScreen.failure( GroupCallFailure( code: "encryption_failed", message: "no key" ) ), "Part of this call could not be encrypted." )
        XCTAssertEqual( CallScreen.failure( GroupCallFailure( code: "something_new" ) ), "Something went wrong in this call." )
    }

    func testTheClockOfACallGoesOnWhateverChangesInIt() {
        // Without it the screen took every change, such as the other side's microphone, for the start of the call.
        var clock = CallClock()
        let start = Date()
        func at( _ seconds: Double, _ phase: String ) -> Int { clock.milliseconds( phase: phase, now: start.addingTimeInterval( seconds ) ) }
        XCTAssertEqual( at( 0, "ringing_out" ), 0 )
        XCTAssertEqual( at( 5, "connecting" ), 0 )
        XCTAssertEqual( at( 6, "in_progress" ), 0 )
        XCTAssertEqual( at( 26, "in_progress" ), 20_000 )
        XCTAssertEqual( at( 36, "reconnecting" ), 30_000 )
        XCTAssertEqual( at( 71, "in_progress" ), 65_000 )
        XCTAssertEqual( at( 72, "idle" ), 0 )
        XCTAssertEqual( at( 80, "in_progress" ), 0, "the next call's own" )
    }

    func testAnSDKListenerHasNoHandToRaise() {
        // The call's own hands are a host's and its site's (`carriesRoomRules`): the SDK's group call has no way to send
        // one, so a listener's dock has no button that would do nothing. An app adds a control of its own (docs).
        let screen = CallsScreen()
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect( x: 0, y: 0, width: 390, height: 844 )
        var state = CallScreenPreview.state( .group )
        state[ "phase" ] = "in_progress"
        screen.apply( state: state )
        let listener = CallsRoomParticipant(
            identity: "me", name: "You", avatar: "", isLocal: true, video: nil, screen: nil,
            speaking: false, audioLevel: 0, muted: true, micMuted: false, handRaised: false,
            isPinned: false, canPublish: false, canAdmin: false, mode: "viewer", lost: false
        )
        screen.setRoster( [ listener ] )
        screen.apply( state: state )

        func labels( _ view: UIView ) -> [ String ] {
            ( view.isHidden ? [] : [ view.accessibilityLabel ].compactMap { $0 } ) + ( view.isHidden ? [] : view.subviews.flatMap( labels ) )
        }
        XCTAssertFalse( labels( screen.view ).contains( "Raise Hand" ) )
    }

    func testEveryoneAModeratorTooHasAHandWhereTheHostLetsEveryoneRaiseOne() {
        // `handsForAll`: someone who can send asks for the next turn too, in a participatory call, and a moderator as a
        // meeting's host can, where a hand is otherwise a broadcast viewer's alone. A moderator's dock then holds Host
        // Controls and the hand both, and still fits a phone 375 points wide, as the dock steps down rather than folds.
        defer { CallsEngine.shared.handsForAll = false }

        func dock( handsForAll: Bool, admin: Bool, width: CGFloat = 390 ) -> [ String ] {
            CallsEngine.shared.handsForAll = handsForAll
            let screen = CallsScreen()
            screen.loadViewIfNeeded()
            screen.view.frame = CGRect( x: 0, y: 0, width: width, height: 844 )
            var state = CallScreenPreview.state( .group )
            state[ "phase" ] = "in_progress"
            state[ "callMode" ] = "participatory"
            screen.apply( state: state )
            let me = CallsRoomParticipant(
                identity: "me", name: "You", avatar: "", isLocal: true, video: nil, screen: nil,
                speaking: false, audioLevel: 0, muted: true, micMuted: false, handRaised: false,
                isPinned: false, canPublish: true, canAdmin: admin, mode: "participant", lost: false
            )
            screen.setRoster( [ me ] )
            screen.apply( state: state )

            screen.view.setNeedsLayout()
            screen.view.layoutIfNeeded()

            func docks( _ view: UIView ) -> [ CallsDock ] {
                ( view as? CallsDock ).map { [ $0 ] } ?? view.subviews.flatMap( docks )
            }
            XCTAssertFalse( docks( screen.view ).isEmpty, "the call screen has no dock to measure" )
            for row in docks( screen.view ).map( \.row ) {
                for control in row.arrangedSubviews where !control.isHidden {
                    let frame = control.convert( control.bounds, to: screen.view )
                    XCTAssertTrue( frame.minX >= 0 && frame.maxX <= width,
                                   "\( control.accessibilityLabel ?? "a control" ) is cut off at \( width ) points: \( frame )" )
                }
            }

            func labels( _ view: UIView ) -> [ String ] {
                ( view.isHidden ? [] : [ view.accessibilityLabel ].compactMap { $0 } ) + ( view.isHidden ? [] : view.subviews.flatMap( labels ) )
            }
            return labels( screen.view )
        }

        XCTAssertTrue( dock( handsForAll: true, admin: false ).contains( "Raise Hand" ) )
        XCTAssertFalse( dock( handsForAll: false, admin: false ).contains( "Raise Hand" ) )
        XCTAssertFalse( dock( handsForAll: false, admin: true ).contains( "Raise Hand" ) )

        let host = dock( handsForAll: true, admin: true, width: 375 )
        XCTAssertTrue( host.contains( "Raise Hand" ) )
        XCTAssertTrue( host.contains( "Host Controls" ) )
    }
}
#endif
