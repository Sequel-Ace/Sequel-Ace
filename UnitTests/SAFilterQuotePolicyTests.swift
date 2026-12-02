import Foundation
import XCTest

final class SAFilterQuotePolicyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var policy: SAFilterQuotePolicy!

    override func setUpWithError() throws {
        suiteName = "SAFilterQuotePolicyTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        policy = SAFilterQuotePolicy(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        policy = nil
        defaults = nil
        super.tearDown()
    }

    func testFreshDefaultsOfferAnUncheckedChoiceOnlyToEligibleRules() {
        XCTAssertEqual(policy.initialChoice(forEligibleRule: true), NSNumber(value: false))
        XCTAssertNil(policy.initialChoice(forEligibleRule: false))
    }

    func testUserChoiceUsesTheExistingPreferenceForNewRules() {
        XCTAssertEqual(policy.recordChoice(true), NSNumber(value: true))
        XCTAssertTrue(defaults.bool(forKey: "SAQuoteEachFilterValue"))
        XCTAssertEqual(SAFilterQuotePolicy(defaults: defaults).initialChoice(forEligibleRule: true), NSNumber(value: true))

        XCTAssertEqual(policy.recordChoice(false), NSNumber(value: false))
        XCTAssertFalse(defaults.bool(forKey: "SAQuoteEachFilterValue"))
        XCTAssertEqual(policy.initialChoice(forEligibleRule: true), NSNumber(value: false))
    }

    func testExistingCheckedAndUncheckedRulesKeepTheirChoiceAfterAnotherRuleChangesTheDefault() {
        for checked in [false, true] {
            let previous = policy.recordChoice(checked)
            policy.recordChoice(!checked)
            let rebuilt = policy.initialChoice(forEligibleRule: true)
            XCTAssertEqual(SAFilterQuotePolicy.choice(rebuilt, preservingPreviousChoice: previous), previous)
        }
    }

    func testEnteringAnEligibleRuleUsesItsInitialChoiceAndLeavingDropsTheOption() {
        let initial = policy.recordChoice(true)
        XCTAssertEqual(SAFilterQuotePolicy.choice(initial, preservingPreviousChoice: nil), initial)
        XCTAssertNil(SAFilterQuotePolicy.choice(nil, preservingPreviousChoice: initial))
    }

    func testLegacyRuleRestoresUncheckedEvenWhenTheNewRuleDefaultIsOn() {
        policy.recordChoice(true)
        let legacy: NSDictionary = ["filterValues": ["'abc,def,ghi'"]]
        XCTAssertEqual(SAFilterQuotePolicy.restoredChoice(fromFilter: legacy, eligible: true), NSNumber(value: false))
        XCTAssertFalse(SAFilterQuotePolicy.isEnabled(inSerializedFilter: legacy))
    }

    func testSavedChoiceIsRestoredIndependentlyOfTheDefaultAndOnlyForEligibleRules() {
        for checked in [false, true] {
            policy.recordChoice(!checked)
            let saved: NSDictionary = ["quoteEachValue": checked]
            XCTAssertEqual(SAFilterQuotePolicy.restoredChoice(fromFilter: saved, eligible: true), NSNumber(value: checked))
            XCTAssertNil(SAFilterQuotePolicy.restoredChoice(fromFilter: saved, eligible: false))
        }
    }

    func testSerializationPreservesTheExistingKeyPresenceAndOtherFilterFields() {
        for checked in [false, true] {
            let filter: NSMutableDictionary = ["filterValues": ["abc, O'Brien"], "enabled": false]
            SAFilterQuotePolicy.store(checked: checked, inSerializedFilter: filter)
            XCTAssertEqual(filter["quoteEachValue"] as? Bool, checked ? true : nil)
            XCTAssertEqual(filter["filterValues"] as? [String], ["abc, O'Brien"])
            XCTAssertEqual(filter["enabled"] as? Bool, false)
            XCTAssertEqual(SAFilterQuotePolicy.isEnabled(inSerializedFilter: filter), checked)
            XCTAssertEqual(SAFilterQuotePolicy.restoredChoice(fromFilter: filter, eligible: true), NSNumber(value: checked))
        }
    }

    func testSerializedFlagRetainsFoundationBooleanValueSemantics() {
        for (value, expected) in [(NSNumber(value: true), true), (NSNumber(value: false), false),
                                  ("YES" as NSString, true), ("NO" as NSString, false)] as [(Any, Bool)] {
            XCTAssertEqual(SAFilterQuotePolicy.isEnabled(inSerializedFilter: ["quoteEachValue": value]), expected)
        }
    }
}
