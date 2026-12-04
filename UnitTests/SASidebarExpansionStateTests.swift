import XCTest

final class SASidebarExpansionStateTests: XCTestCase {
    private final class SAFixture {
        let state = SASidebarExpansionState(loadingLabel: "Loading", unavailableLabel: "Unavailable")
        var acceptsRequests = true
        var attempts: [String] = []
        var pending: [([String]?) -> Void] = []
        var changes: [String] = []

        func setExpanded(_ expanded: Bool, for object: String = "users") {
            state.setExpanded(expanded, for: object, startRequest: { completion in
                self.attempts.append(object)
                guard self.acceptsRequests else { return false }
                self.pending.append(completion)
                return true
            }, didChange: { [weak self] in
                self?.changes.append(object)
            })
        }

        func key(_ keyCode: UInt16) {
            if let expanded = SASidebarExpansionState.requestedExpansion(
                keyCode: keyCode, hasModifiers: false, selectedRowCount: 1
            ) {
                setExpanded(expanded)
            }
        }
    }

    func testRightOpensAndLeftClosesASingleSelectedRow() {
        XCTAssertEqual(SASidebarExpansionState.requestedExpansion(keyCode: 124, hasModifiers: false, selectedRowCount: 1), true)
        XCTAssertEqual(SASidebarExpansionState.requestedExpansion(keyCode: 123, hasModifiers: false, selectedRowCount: 1), false)
    }

    func testModifiedArrowsMultipleSelectionAndOtherKeysKeepTheirNormalHandling() {
        for key: UInt16 in [123, 124] {
            XCTAssertNil(SASidebarExpansionState.requestedExpansion(keyCode: key, hasModifiers: true, selectedRowCount: 1))
            for count in [0, 2] {
                XCTAssertNil(SASidebarExpansionState.requestedExpansion(keyCode: key, hasModifiers: false, selectedRowCount: count))
            }
        }
        for key: UInt16 in [0, 36, 125, 126] {
            XCTAssertNil(SASidebarExpansionState.requestedExpansion(keyCode: key, hasModifiers: false, selectedRowCount: 1))
        }
    }

    func testRepeatedRightDoesNotRefetchAndRepeatedLeftDoesNotChangeTheClosedRow() {
        let fixture = SAFixture()
        fixture.key(123)
        XCTAssertTrue(fixture.changes.isEmpty)
        fixture.key(124)
        fixture.key(124)
        XCTAssertEqual(fixture.attempts, ["users"])
        XCTAssertEqual(fixture.changes.count, 1)
        fixture.pending[0](["id · int"])
        fixture.key(124)
        XCTAssertEqual(fixture.attempts.count, 1)
        fixture.key(123)
        fixture.key(123)
        XCTAssertFalse(fixture.state.isExpanded("users"))
        XCTAssertEqual(fixture.changes.count, 3)
    }

    func testAcceptedRequestShowsLoadingThenPreservesColumnOrderAndFullTypes() {
        let fixture = SAFixture()
        XCTAssertTrue(fixture.state.isEmpty)
        fixture.setExpanded(true)
        XCTAssertEqual(fixture.state.labels(for: "users"), ["Loading"])
        let columns = ["id · int unsigned", "name · varchar(64)", "total · decimal(10,2)"]
        fixture.pending[0](columns)
        XCTAssertEqual(fixture.state.labels(for: "users"), columns)
        XCTAssertEqual(fixture.changes, ["users", "users"])
    }

    func testTableAndViewEntriesExpandIndependentlyThroughTheSameState() {
        let fixture = SAFixture()
        fixture.setExpanded(true, for: "users")
        fixture.setExpanded(true, for: "active_users")
        fixture.pending[0](["id · int", "email · varchar(128)"])
        fixture.pending[1](["id · int"])
        fixture.setExpanded(false, for: "users")
        XCTAssertNil(fixture.state.labels(for: "users"))
        XCTAssertTrue(fixture.state.isExpanded("active_users"))
        XCTAssertEqual(fixture.state.labels(for: "active_users"), ["id · int"])
        XCTAssertEqual(fixture.attempts, ["users", "active_users"])
    }

    func testPinnedAndOrdinaryEntriesShareOneRequestAndExpansion() {
        let fixture = SAFixture()
        let pinnedEntry = "users"
        let ordinaryEntry = "users"
        fixture.setExpanded(true, for: pinnedEntry)
        fixture.setExpanded(true, for: ordinaryEntry)
        XCTAssertEqual(fixture.attempts.count, 1)
        fixture.pending[0](["name · varchar(64)"])
        XCTAssertEqual(fixture.state.labels(for: pinnedEntry), fixture.state.labels(for: ordinaryEntry))
        fixture.setExpanded(false, for: ordinaryEntry)
        XCTAssertFalse(fixture.state.isExpanded(pinnedEntry))
    }

    func testCanonicallyEquivalentObjectNamesKeepSeparateRequestsAndColumns() {
        let fixture = SAFixture()
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        fixture.setExpanded(true, for: composed)
        XCTAssertFalse(fixture.state.isExpanded(decomposed))
        XCTAssertNil(fixture.state.labels(for: decomposed))
        fixture.setExpanded(true, for: decomposed)
        XCTAssertEqual(fixture.pending.count, 2)
        guard fixture.pending.count == 2 else { return }
        fixture.pending[0](["first · int"])
        fixture.pending[1](["second · varchar(64)"])
        XCTAssertEqual(fixture.state.labels(for: composed), ["first · int"])
        XCTAssertEqual(fixture.state.labels(for: decomposed), ["second · varchar(64)"])
        fixture.setExpanded(false, for: composed)
        XCTAssertFalse(fixture.state.isExpanded(composed))
        XCTAssertTrue(fixture.state.isExpanded(decomposed))
        XCTAssertEqual(fixture.state.labels(for: decomposed), ["second · varchar(64)"])
    }

    func testBusyControllerRejectionLeavesNoLoadingOrExpandedState() {
        let fixture = SAFixture()
        fixture.acceptsRequests = false
        fixture.setExpanded(true)
        XCTAssertTrue(fixture.state.isEmpty)
        XCTAssertFalse(fixture.state.isExpanded("users"))
        XCTAssertNil(fixture.state.labels(for: "users"))
        XCTAssertTrue(fixture.pending.isEmpty)
        XCTAssertTrue(fixture.changes.isEmpty)
    }

    func testSameNamedProcedureDoesNotExposeExpandedTableColumnsToVoiceOver() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.pending[0](["id · int", "name · varchar(64)"])

        // SPTableTypeProc = 2; keep in sync with SPConstants.h.
        XCTAssertNil(fixture.state.accessibilityValue(for: "users", objectType: 2))
        XCTAssertEqual(fixture.state.accessibilityValue(for: "users", objectType: 0),
                       "users, id · int, name · varchar(64)")
    }

    func testSameNamedFunctionDoesNotExposeExpandedViewColumnsToVoiceOver() {
        let fixture = SAFixture()
        fixture.setExpanded(true, for: "active_users")
        fixture.pending[0](["email · varchar(128)"])

        // SPTableTypeFunc = 3; keep in sync with SPConstants.h.
        XCTAssertNil(fixture.state.accessibilityValue(for: "active_users", objectType: 3))
        XCTAssertEqual(fixture.state.accessibilityValue(for: "active_users", objectType: 1),
                       "active_users, email · varchar(128)")
    }

    func testAccessibilityEligibilityIsCheckedForEveryReusedRowAndStatus() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        for status in ["Loading", "Unavailable"] {
            // None, table, view, procedure, function, event, and new-database placeholder.
            // Raw values mirror SPTableType in SPConstants.h without importing project ObjC types.
            for type in [0, 2, 1, 3, -1, 4, 5, 0] {
                XCTAssertEqual(fixture.state.accessibilityValue(for: "users", objectType: type),
                               type == 0 || type == 1 ? "users, \(status)" : nil, "type \(type)")
            }
            fixture.pending[0](nil)
        }
        fixture.setExpanded(false)
        for type in [0, 1, 2, 3] {
            XCTAssertNil(fixture.state.accessibilityValue(for: "users", objectType: type))
        }
    }

    func testAlreadyExpandedObjectCanCollapseWhileTheControllerIsBusy() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.acceptsRequests = false
        fixture.setExpanded(false)
        XCTAssertTrue(fixture.state.isEmpty)
        XCTAssertEqual(fixture.attempts.count, 1)
        XCTAssertEqual(fixture.changes.count, 2)
    }

    func testResponseAfterCollapseDoesNotRestoreTheRowOrRequestARedraw() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.setExpanded(false)
        fixture.pending[0](["stale · int"])
        XCTAssertTrue(fixture.state.isEmpty)
        XCTAssertNil(fixture.state.labels(for: "users"))
        XCTAssertEqual(fixture.changes.count, 2)
    }

    func testCollapseAndReopenIgnoresTheEarlierResponseBeforeAndAfterTheNewResult() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.setExpanded(false)
        fixture.setExpanded(true)
        fixture.pending[0](["stale · int"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["Loading"])
        XCTAssertEqual(fixture.changes.count, 3)
        fixture.pending[1](["current · varchar(64)"])
        fixture.pending[0](["stale · int"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["current · varchar(64)"])
        XCTAssertEqual(fixture.changes.count, 4)
    }

    func testResetClearsAllEntriesAndIgnoresTheirPendingResponses() {
        let fixture = SAFixture()
        fixture.setExpanded(true, for: "users")
        fixture.setExpanded(true, for: "active_users")
        fixture.state.reset()
        for complete in fixture.pending { complete(["stale · int"]) }
        XCTAssertTrue(fixture.state.isEmpty)
        XCTAssertFalse(fixture.state.isExpanded("users"))
        XCTAssertFalse(fixture.state.isExpanded("active_users"))
        XCTAssertEqual(fixture.changes.count, 2)
    }

    func testResetAndReopenTheSameNameCannotAcceptTheOldDatabasesResponse() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.state.reset()
        fixture.setExpanded(true)
        fixture.pending[0](["old_database · int"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["Loading"])
        fixture.pending[1](["new_database · int"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["new_database · int"])
        XCTAssertEqual(fixture.changes.count, 3)
    }

    func testReopeningFetchesCurrentMetadataInsteadOfReusingThePreviousLabels() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.pending[0](["id · int"])
        fixture.setExpanded(false)
        fixture.setExpanded(true)
        XCTAssertEqual(fixture.attempts.count, 2)
        XCTAssertEqual(fixture.state.labels(for: "users"), ["Loading"])
        fixture.pending[1](["id · bigint", "name · varchar(64)"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["id · bigint", "name · varchar(64)"])
    }

    func testFailedLookupShowsUnavailableAndCanBeRetriedAfterReopening() {
        let fixture = SAFixture()
        fixture.setExpanded(true)
        fixture.pending[0](nil)
        XCTAssertTrue(fixture.state.isExpanded("users"))
        XCTAssertEqual(fixture.state.labels(for: "users"), ["Unavailable"])
        fixture.setExpanded(false)
        fixture.setExpanded(true)
        fixture.pending[1](["id · int"])
        XCTAssertEqual(fixture.state.labels(for: "users"), ["id · int"])
    }

    func testPendingResponseDoesNotKeepTheExpansionStateAlive() {
        var state: SASidebarExpansionState? = SASidebarExpansionState(loadingLabel: "Loading", unavailableLabel: "Unavailable")
        weak let observedState = state
        var complete: (([String]?) -> Void)?
        var changes = 0
        state?.setExpanded(true, for: "users", startRequest: {
            complete = $0
            return true
        }, didChange: { changes += 1 })
        state = nil
        XCTAssertNil(observedState)
        complete?(["id · int"])
        XCTAssertEqual(changes, 1)
    }
}
