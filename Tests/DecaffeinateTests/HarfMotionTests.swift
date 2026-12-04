import SwiftUI
import XCTest

@testable import Decaffeinate

final class HarfMotionTests: XCTestCase {

    func testDurationTokensMatchX2MotionLadder() {
        XCTAssertEqual(HarfMotion.Duration.all, [0.05, 0.1, 0.2, 0.4, 0.8])
    }

    func testResolvedAnimationSuppressesMotionWhenReduceMotionIsEnabled() {
        XCTAssertNil(HarfMotion.resolvedAnimation(HarfMotion.press, reduceMotion: true))
        XCTAssertNil(HarfMotion.resolvedAnimation(HarfMotion.hover, reduceMotion: true))
        XCTAssertNil(HarfMotion.resolvedAnimation(HarfMotion.disclosure, reduceMotion: true))
    }

    func testResolvedAnimationPreservesAnimationWhenReduceMotionIsDisabled() {
        XCTAssertEqual(
            HarfMotion.resolvedAnimation(HarfMotion.press, reduceMotion: false), HarfMotion.press)
        XCTAssertEqual(
            HarfMotion.resolvedAnimation(HarfMotion.hover, reduceMotion: false), HarfMotion.hover)
        XCTAssertEqual(
            HarfMotion.resolvedAnimation(HarfMotion.disclosure, reduceMotion: false),
            HarfMotion.disclosure)
        XCTAssertNil(HarfMotion.resolvedAnimation(nil, reduceMotion: false))
    }

    func testResolvedTransitionStyleDegradesToIdentityUnderReduceMotion() {
        XCTAssertEqual(
            HarfMotion.resolvedTransitionStyle(.slideLeading, reduceMotion: true), .identity)
        XCTAssertEqual(
            HarfMotion.resolvedTransitionStyle(.identity, reduceMotion: true), .identity)
        XCTAssertEqual(
            HarfMotion.resolvedTransitionStyle(.slideLeading, reduceMotion: false), .slideLeading)
    }

    func testPerformExecutesBodyAndReturnsValueForBothReduceMotionModes() {
        var count = 0
        let reducedResult = HarfMotion.perform(reduceMotion: true) {
            count += 1
            return "reduced"
        }
        XCTAssertEqual(reducedResult, "reduced")
        XCTAssertEqual(count, 1)

        let animatedResult = HarfMotion.perform(HarfMotion.disclosure, reduceMotion: false) {
            count += 1
            return "animated"
        }
        XCTAssertEqual(animatedResult, "animated")
        XCTAssertEqual(count, 2)
    }
}
