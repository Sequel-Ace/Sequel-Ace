//
//  SAMultiDatabaseQueryTests.swift
//  Unit Tests
//
//  Tests for the logic behind "Run on Multiple Databases...": statement
//  checks, run order and stopping, and the database selection.
//

import XCTest

final class SAMultiDatabaseQueryTests: XCTestCase {

    private typealias Result = SAMultiDatabaseQueryResult

    // MARK: - Plan

    func testPlanTrimsAndDropsBlankAndCommentOnlyStatements() throws {
        let plan = try SAMultiDatabaseQueryPlan(queries: ["\n ALTER TABLE a ADD b INT ", "  \n", "-- done\n", "UPDATE a SET b = 1"])
        XCTAssertEqual(plan.statements, ["ALTER TABLE a ADD b INT", "UPDATE a SET b = 1"])
        XCTAssertEqual(plan.sql, "ALTER TABLE a ADD b INT;\nUPDATE a SET b = 1")
    }

    func testSeparatorIsKeptOutOfATrailingLineComment() throws {
        let plan = try SAMultiDatabaseQueryPlan(queries: ["SELECT 1 -- one", "SELECT 2\n# two", "SELECT 3", "SELECT 4 -- four"])
        XCTAssertEqual(plan.statements, ["SELECT 1 -- one", "SELECT 2\n# two", "SELECT 3", "SELECT 4 -- four"])
        XCTAssertEqual(plan.sql, "SELECT 1 -- one\n;\nSELECT 2\n# two\n;\nSELECT 3;\nSELECT 4 -- four")
    }

    func testStatementsWithTheirOwnSemicolonsGetACustomDelimiter() throws {
        let procedure = "CREATE PROCEDURE p() BEGIN UPDATE t SET a = 1; DELETE FROM t; END"
        XCTAssertEqual(
            try SAMultiDatabaseQueryPlan(queries: [procedure]).sql,
            "DELIMITER //\n\(procedure)\n//\nDELIMITER ;"
        )
        XCTAssertEqual(
            try SAMultiDatabaseQueryPlan(queries: ["SELECT 1 -- one", procedure]).sql,
            "DELIMITER //\nSELECT 1 -- one\n//\n\(procedure)\n//\nDELIMITER ;"
        )
    }

    func testCustomDelimiterDoesNotOccurInTheStatements() throws {
        let procedure = "CREATE PROCEDURE p() BEGIN SELECT 'http://example.com'; SELECT '///'; END"
        XCTAssertEqual(
            try SAMultiDatabaseQueryPlan(queries: [procedure]).sql,
            "DELIMITER ////\n\(procedure)\n////\nDELIMITER ;"
        )
    }

    func testRecalledEntryWithADelimiterIsKeptApartFromTheTextAroundIt() throws {
        let entry = try SAMultiDatabaseQueryPlan(queries: ["CREATE PROCEDURE p() BEGIN SELECT 1; END"]).sql
        func inserted(_ entry: String, replacing selection: String, in text: String) -> String {
            SAQueryHistoryDelimiterBoundary.textToInsert(for: entry, replacing: (text as NSString).range(of: selection), in: text)
        }
        XCTAssertEqual(inserted(entry, replacing: "X", in: "SELECT 1;XSELECT 2"), "\n\(entry)\n")
        XCTAssertEqual(inserted(entry, replacing: "X", in: "SELECT 1;\nX\nSELECT 2"), entry)
        XCTAssertEqual(inserted(entry, replacing: "X", in: "X"), entry)
        // The history menu adds the line break in front itself.
        XCTAssertEqual(inserted("\n" + entry, replacing: "X", in: "SELECT 1;XSELECT 2"), "\n\(entry)\n")
        // Other entries are inserted as before.
        XCTAssertEqual(inserted("SELECT 3;", replacing: "X", in: "SELECT 1;XSELECT 2"), "SELECT 3;")
        XCTAssertEqual(inserted("SELECT delimiter FROM t", replacing: "X", in: "(X)"), "SELECT delimiter FROM t")
    }

    func testExportedHistoryKeepsEntriesWithADelimiterApart() throws {
        let entry = try SAMultiDatabaseQueryPlan(queries: ["CREATE PROCEDURE p() BEGIN SELECT 1; END"]).sql
        XCTAssertEqual(
            SAQueryHistoryDelimiterBoundary.script(from: ["SELECT 1", entry, "SELECT 2;", "SELECT 3"]),
            "SELECT 1;\n\(entry)\nSELECT 2;;\nSELECT 3"
        )
        XCTAssertEqual(SAQueryHistoryDelimiterBoundary.script(from: []), "")
        // A line that only looks like the command, inside a string or comment.
        for entry in ["SELECT 'a\ndelimiter x'", "SELECT 1 /*\nDELIMITER ;*/"] {
            XCTAssertEqual(SAQueryHistoryDelimiterBoundary.script(from: [entry, "SELECT 2"]), "\(entry);\nSELECT 2")
        }
    }

    func testQuotedAndCommentedSemicolonsNeedNoCustomDelimiter() throws {
        let queries = ["UPDATE t SET a = 'x;y', b = \"it\\\"s;\"", "SELECT `a;b` /* one; two */ FROM t", "SELECT @`v;w`"]
        XCTAssertEqual(try SAMultiDatabaseQueryPlan(queries: queries).sql, queries.joined(separator: ";\n"))
    }

    func testPlanWithoutStatementsIsRejected() {
        for queries in [[], ["  "], ["/* nothing */", "# here"]] as [[String]] {
            XCTAssertThrowsError(try SAMultiDatabaseQueryPlan(queries: queries)) {
                XCTAssertEqual($0 as? SAMultiDatabaseQueryPlan.PlanError, .noStatements)
            }
        }
    }

    func testPlanRejectsStatementsThatSelectADatabase() {
        for statement in ["USE other", "use `other`", "/* note */ USE other", "/*!50000 USE other */"] {
            XCTAssertThrowsError(
                try SAMultiDatabaseQueryPlan(queries: ["SELECT 1", statement], serverVersion: 80044),
                statement
            ) {
                XCTAssertEqual($0 as? SAMultiDatabaseQueryPlan.PlanError, .changesDatabase)
            }
        }
    }

    func testPlanAcceptsStatementsThatOnlyMentionUse() throws {
        let queries = ["SELECT * FROM t USE INDEX (i)", "UPDATE t SET note = 'USE other'", "DROP TABLE used"]
        XCTAssertEqual(try SAMultiDatabaseQueryPlan(queries: queries).statements, queries)
    }

    func testPlanDescribesWhatTheStatementsDo() throws {
        let select = try SAMultiDatabaseQueryPlan(queries: ["SELECT 1"])
        XCTAssertFalse(select.mayModifyData)
        XCTAssertTrue(select.mayReturnRows)
        XCTAssertFalse(select.mayChangeSchema)

        let update = try SAMultiDatabaseQueryPlan(queries: ["UPDATE t SET created = 1"])
        XCTAssertTrue(update.mayModifyData)
        XCTAssertFalse(update.mayReturnRows)
        XCTAssertFalse(update.mayChangeSchema)

        let alter = try SAMultiDatabaseQueryPlan(queries: ["SELECT 1", "-- add column\nalter table t ADD c INT"])
        XCTAssertTrue(alter.mayModifyData)
        XCTAssertTrue(alter.mayReturnRows)
        XCTAssertTrue(alter.mayChangeSchema)
    }

    // MARK: - Run

    /// Runs against a scripted connection and records what was sent where.
    private func run(
        _ statements: [String],
        on databases: [String],
        continueOnFailure: Bool = false,
        isCancelled: @escaping () -> Bool = { false },
        respond: (String, String) -> SAMultiDatabaseStatementResult
    ) -> (results: [Result], sent: [String]) {
        var sent: [String] = []
        let results = SAMultiDatabaseQueryRunner.run(
            statements: statements,
            on: databases,
            continueOnFailure: continueOnFailure,
            isCancelled: isCancelled,
            willRun: { _, _ in },
            execute: { statement, database in
                sent.append("\(database):\(statement)")
                return respond(statement, database)
            }
        )
        return (results, sent)
    }

    func testEveryStatementRunsInOneDatabaseBeforeTheNext() {
        let (results, sent) = run(["s1", "s2"], on: ["a", "b"]) { _, database in
            .success(affectedRows: database == "a" ? 2 : 0)
        }
        XCTAssertEqual(sent, ["a:s1", "a:s2", "b:s1", "b:s2"])
        XCTAssertEqual(results, [
            Result(database: "a", outcome: .succeeded(affectedRows: 4)),
            Result(database: "b", outcome: .succeeded(affectedRows: 0)),
        ])
    }

    func testFailureStopsTheRunByDefault() {
        let (results, sent) = run(["s1", "s2", "s3"], on: ["a", "b", "c"]) { statement, database in
            database == "b" && statement == "s2" ? .failure(message: "Duplicate column") : .success(affectedRows: 0)
        }
        XCTAssertEqual(sent, ["a:s1", "a:s2", "a:s3", "b:s1", "b:s2"])
        XCTAssertEqual(results.map(\.outcome), [
            .succeeded(affectedRows: 0),
            .failed(statement: 2, message: "Duplicate column"),
            .notRun,
        ])
    }

    func testContinuingAfterAFailureStillSkipsTheRestOfThatDatabase() {
        let (results, sent) = run(["s1", "s2"], on: ["a", "b"], continueOnFailure: true) { _, database in
            database == "a" ? .failure(message: "No such table") : .success(affectedRows: 1)
        }
        XCTAssertEqual(sent, ["a:s1", "b:s1", "b:s2"])
        XCTAssertEqual(results.map(\.outcome), [
            .failed(statement: 1, message: "No such table"),
            .succeeded(affectedRows: 2),
        ])
    }

    func testLostConnectionEndsTheRunEvenWhenContinuing() {
        let (results, sent) = run(["s1"], on: ["a", "b"], continueOnFailure: true) { _, _ in
            .connectionLost(message: "Gone")
        }
        XCTAssertEqual(sent, ["a:s1"])
        XCTAssertEqual(results.map(\.outcome), [.failed(statement: 1, message: "Gone"), .notRun])
    }

    func testCancelledStatementEndsTheRunEvenWhenContinuing() {
        let (results, sent) = run(["s1", "s2"], on: ["a", "b"], continueOnFailure: true) { _, _ in .cancelled }
        XCTAssertEqual(sent, ["a:s1"])
        XCTAssertEqual(results.map(\.outcome), [.cancelled(statement: 1), .notRun])
    }

    func testStopBetweenStatementsSendsNothingMore() {
        let cancellation = SAMultiDatabaseQueryCancellation(cancelStatement: {})
        let (results, sent) = run(["s1", "s2"], on: ["a", "b"], isCancelled: { cancellation.isCancelled }) { _, _ in
            cancellation.cancel()
            return .success(affectedRows: 0)
        }
        XCTAssertEqual(sent, ["a:s1"])
        XCTAssertEqual(results.map(\.outcome), [.cancelled(statement: 2), .notRun])
    }

    func testStopAfterADatabaseFinishedKeepsItsSuccess() {
        let cancellation = SAMultiDatabaseQueryCancellation(cancelStatement: {})
        let (results, _) = run(["s1"], on: ["a", "b"], isCancelled: { cancellation.isCancelled }) { _, _ in
            cancellation.cancel()
            return .success(affectedRows: 3)
        }
        XCTAssertEqual(results.map(\.outcome), [.succeeded(affectedRows: 3), .notRun])
    }

    func testStopBeforeTheFirstStatementOfADatabaseSendsNothing() {
        // Stopped after the run moved on to "b", but before anything was sent there.
        var database = ""
        var sent: [String] = []
        let results = SAMultiDatabaseQueryRunner.run(
            statements: ["s1"],
            on: ["a", "b", "c"],
            continueOnFailure: true,
            isCancelled: { database == "b" },
            willRun: { name, _ in database = name },
            execute: { statement, name in
                sent.append("\(name):\(statement)")
                return .success(affectedRows: 0)
            }
        )
        XCTAssertEqual(sent, ["a:s1"])
        XCTAssertEqual(results.map(\.outcome), [.succeeded(affectedRows: 0), .notRun, .notRun])
    }

    // MARK: - Cancellation

    func testNothingIsAdmittedAfterAStop() {
        let cancellation = SAMultiDatabaseQueryCancellation(cancelStatement: {})
        XCTAssertEqual(cancellation.runUnlessCancelled { 1 }, 1)
        cancellation.cancel()
        XCTAssertTrue(cancellation.isCancelled)
        XCTAssertNil(cancellation.runUnlessCancelled { 1 })
    }

    func testStopIsRepeatedWhileAnAdmittedStatementRuns() {
        // The connection ignores the first two requests, as it does when they
        // arrive before it has taken the statement.
        let stopped = DispatchSemaphore(value: 0)
        var requests = 0
        let cancellation = SAMultiDatabaseQueryCancellation {
            requests += 1
            if requests == 3 { stopped.signal() }
        }
        let result = cancellation.runUnlessCancelled { () -> DispatchTimeoutResult in
            cancellation.cancel()
            return stopped.wait(timeout: .now() + 5)
        }
        XCTAssertEqual(result, .success)
    }

    func testStopIsNotRepeatedOnceTheStatementEnded() {
        let repeated = expectation(description: "asked to stop with no statement running")
        repeated.isInverted = true
        let cancellation = SAMultiDatabaseQueryCancellation { repeated.fulfill() }
        _ = cancellation.runUnlessCancelled { 1 }
        cancellation.cancel()
        wait(for: [repeated], timeout: 0.2)
    }

    // MARK: - Result text

    func testResultText() {
        let results = [
            Result(database: "a", outcome: .succeeded(affectedRows: 1)),
            Result(database: "b", outcome: .succeeded(affectedRows: 12)),
            Result(database: "c", outcome: .failed(statement: 2, message: "100% wrong")),
            Result(database: "d", outcome: .cancelled(statement: 3)),
            Result(database: "e", outcome: .notRun),
        ]
        XCTAssertEqual(SAMultiDatabaseQueryResultFormatter.summary(of: results), "Succeeded on 2 of 5 databases")
        XCTAssertEqual(results.map(SAMultiDatabaseQueryResultFormatter.detail(of:)), [
            "1 row affected",
            "12 rows affected",
            "Failed at statement 2: 100% wrong",
            "Stopped at statement 3",
            "Not run",
        ])
    }

    // MARK: - Selection

    private func model(_ databases: [String]) throws -> SAMultiDatabasePickerModel {
        SAMultiDatabasePickerModel(
            plan: try SAMultiDatabaseQueryPlan(queries: ["SELECT 1"]),
            databases: databases,
            currentDatabase: databases.first
        )
    }

    func testNothingIsSelectedInitially() throws {
        XCTAssertEqual(try model(["dev", "staging"]).selectedDatabases, [])
    }

    func testSelectionKeepsListOrder() throws {
        let model = try model(["dev", "slides", "staging"])
        model[isSelected: "staging"] = true
        model[isSelected: "dev"] = true
        XCTAssertEqual(model.selectedDatabases, ["dev", "staging"])
        model[isSelected: "dev"] = false
        XCTAssertEqual(model.selectedDatabases, ["staging"])
    }

    func testSelectAllActsOnFilteredDatabasesAndKeepsHiddenOnes() throws {
        let model = try model(["client_a", "client_b", "dev"])
        model[isSelected: "dev"] = true
        model.filter = " CLIENT "
        XCTAssertEqual(model.visibleDatabases, ["client_a", "client_b"])

        model.selectAllVisible()
        XCTAssertEqual(model.selectedDatabases, ["client_a", "client_b", "dev"])
        model.deselectAllVisible()
        XCTAssertEqual(model.selectedDatabases, ["dev"])
    }
}
