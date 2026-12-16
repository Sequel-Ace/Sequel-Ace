//
//  SAMultiDatabaseQuery.swift
//  Sequel Ace
//
//  Logic behind "Run on Multiple Databases...": which statements may be run,
//  the order they run in, when a run stops, and the database selection shown
//  in the sheet. The connection is reached only through a closure, so this
//  file stays free of project ObjC types and is compiled into BOTH the app
//  and Unit Tests targets.
//

import Combine
import Foundation

// MARK: - Plan

/// The statements of one run, checked before the user is asked where to run them.
struct SAMultiDatabaseQueryPlan: Equatable {

    enum PlanError: Error, Equatable {
        /// Nothing but whitespace and comments.
        case noStatements
        /// A `USE` would move the statements after it away from the database
        /// the user ticked, so the same script would hit one database repeatedly.
        case changesDatabase
    }

    let statements: [String]
    /// At least one statement is not known to be read-only.
    let mayModifyData: Bool
    /// At least one statement is known to be read-only, so probably returns rows.
    let mayReturnRows: Bool
    /// The table and database lists can be out of date after the run.
    let mayChangeSchema: Bool

    init(queries: [String], serverVersion: Int? = nil, serverIsMariaDB: Bool = false) throws {
        var statements: [String] = []
        var mayChangeSchema = false

        for query in queries {
            let sql = SPCustomQuerySQLClassifier.stripSQLComments(
                query,
                serverVersion: serverVersion,
                serverIsMariaDB: serverIsMariaDB
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if sql.isEmpty { continue }

            statements.append(query.trimmingCharacters(in: .whitespacesAndNewlines))
            if sql.range(of: #"^(create|alter|drop|rename)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
                mayChangeSchema = true
            }
        }
        guard statements.isEmpty == false else { throw PlanError.noStatements }

        // A name no statement can contain: anything else coming back means
        // the statement selected a database itself.
        let placeholder = UUID().uuidString
        let changesDatabase = statements.contains { statement in
            SASQLDatabaseContext.databaseName(
                afterSuccessfulQuery: statement,
                currentDatabase: placeholder,
                databaseNamesAreCaseSensitive: true,
                serverVersion: serverVersion ?? 0,
                serverIsMariaDB: serverIsMariaDB
            ) != placeholder
        }
        guard changesDatabase == false else { throw PlanError.changesDatabase }

        let readOnlyCount = statements.filter {
            SPCustomQuerySQLClassifier.isQuerySafeWithoutDestructiveWarning(
                $0,
                serverVersion: serverVersion,
                serverIsMariaDB: serverIsMariaDB
            )
        }.count

        self.statements = statements
        self.mayChangeSchema = mayChangeSchema
        mayModifyData = readOnlyCount < statements.count
        mayReturnRows = readOnlyCount > 0
    }

    /// The statements as shown in the sheet and stored in the query history,
    /// from where they must split into the same statements when run again.
    var sql: String {
        if statements.contains(where: Self.containsUnquotedSemicolon) {
            return sqlWithCustomDelimiter
        }
        // A separator behind a trailing line comment would be part of the
        // comment, so it goes on a line of its own there.
        return statements.dropLast().map { statement in
            let lastLine = statement.components(separatedBy: .newlines).last ?? ""
            let mayEndInComment = lastLine.contains("--") || lastLine.contains("#")
            return statement + (mayEndInComment ? "\n;\n" : ";\n")
        }.joined() + (statements.last ?? "")
    }

    /// For statements with semicolons of their own, such as a CREATE PROCEDURE.
    private var sqlWithCustomDelimiter: String {
        var delimiter = "//"
        while statements.contains(where: { $0.contains(delimiter) }) {
            delimiter += "/"
        }
        // On lines of its own, the delimiter can't join up with the end of a
        // statement or be part of a trailing line comment. Nothing may follow
        // the last command: the history trims entries and adds a missing ";",
        // which would become part of the delimiter.
        return "DELIMITER \(delimiter)\n"
            + statements.map { "\($0)\n\(delimiter)\n" }.joined()
            + "DELIMITER ;"
    }

    private static func containsUnquotedSemicolon(_ statement: String) -> Bool {
        let quotes = CharacterSet(charactersIn: "'\"`")
        return SPCustomQuerySQLClassifier.sqlTokens(from: SPCustomQuerySQLClassifier.stripSQLComments(statement)).contains {
            $0.contains(";") && $0.rangeOfCharacter(from: quotes) == nil
        }
    }
}

// MARK: - Run

/// What the connection reported for one statement.
enum SAMultiDatabaseStatementResult: Equatable {
    case success(affectedRows: UInt64)
    case failure(message: String)
    /// As `failure`, but the session is gone. Even when the connection was
    /// restored since, whether the statement took effect is unknown.
    case connectionLost(message: String)
    case cancelled
}

struct SAMultiDatabaseQueryResult: Identifiable, Equatable {

    enum Outcome: Equatable {
        case succeeded(affectedRows: UInt64)
        /// `statement` is 1-based. The statements before it did run.
        case failed(statement: Int, message: String)
        case cancelled(statement: Int)
        case notRun
    }

    let database: String
    let outcome: Outcome

    var id: String { database }

    var succeeded: Bool {
        if case .succeeded = outcome { return true }
        return false
    }
}

enum SAMultiDatabaseQueryRunner {

    /// Runs every statement on one database before moving on to the next.
    ///
    /// The first error in a database always skips the rest of its statements,
    /// since later ones usually build on the one that failed. Whether the
    /// remaining databases still run is the user's choice; a stop or a lost
    /// connection ends the whole run either way.
    ///
    /// - Returns: One result per database, in order, including those not reached.
    static func run(
        statements: [String],
        on databases: [String],
        continueOnFailure: Bool,
        isCancelled: () -> Bool,
        willRun: (_ database: String, _ index: Int) -> Void,
        execute: (_ statement: String, _ database: String) -> SAMultiDatabaseStatementResult
    ) -> [SAMultiDatabaseQueryResult] {
        var results: [SAMultiDatabaseQueryResult] = []
        var stopped = false

        for (index, database) in databases.enumerated() {
            if stopped || isCancelled() {
                stopped = true
                results.append(SAMultiDatabaseQueryResult(database: database, outcome: .notRun))
                continue
            }

            willRun(database, index)

            var affectedRows: UInt64 = 0
            var outcome: SAMultiDatabaseQueryResult.Outcome?

            for (offset, statement) in statements.enumerated() {
                let number = offset + 1
                // A stop between two statements has no running query to cancel.
                if isCancelled() {
                    outcome = offset == 0 ? .notRun : .cancelled(statement: number)
                    stopped = true
                    break
                }

                switch execute(statement, database) {
                case .success(let rows):
                    affectedRows += rows
                    continue
                case .failure(let message):
                    outcome = .failed(statement: number, message: message)
                    stopped = !continueOnFailure
                case .connectionLost(let message):
                    outcome = .failed(statement: number, message: message)
                    stopped = true
                case .cancelled:
                    outcome = .cancelled(statement: number)
                    stopped = true
                }
                break
            }

            results.append(SAMultiDatabaseQueryResult(
                database: database,
                outcome: outcome ?? .succeeded(affectedRows: affectedRows)
            ))
        }

        return results
    }
}

enum SAMultiDatabaseQueryResultFormatter {

    static func summary(of results: [SAMultiDatabaseQueryResult]) -> String {
        String(
            format: NSLocalizedString("Succeeded on %1$ld of %2$ld databases", comment: "multi-database query results : title. $1 is the number of databases without errors, $2 the number selected"),
            results.filter(\.succeeded).count,
            results.count
        )
    }

    static func detail(of result: SAMultiDatabaseQueryResult) -> String {
        switch result.outcome {
        case .succeeded(let rows) where rows == 1:
            return NSLocalizedString("1 row affected", comment: "multi-database query results : one row changed in this database")
        case .succeeded(let rows):
            return String(
                format: NSLocalizedString("%llu rows affected", comment: "multi-database query results : number of rows changed in this database"),
                rows
            )
        case .failed(let statement, let message):
            return String(
                format: NSLocalizedString("Failed at statement %1$ld: %2$@", comment: "multi-database query results : $1 is the number of the failing statement, $2 the server's error message"),
                statement,
                message
            )
        case .cancelled(let statement):
            return String(
                format: NSLocalizedString("Stopped at statement %ld", comment: "multi-database query results : the user stopped the run at this statement"),
                statement
            )
        case .notRun:
            return NSLocalizedString("Not run", comment: "multi-database query results : the run ended before reaching this database")
        }
    }
}

/// Set from the main thread by the task window's Stop button and read by the
/// thread running the statements.
///
/// The connection forgets a stop that reaches it while no statement is pending,
/// which includes the moment between admitting a statement here and the
/// connection taking it. So the stop is repeated for as long as an admitted
/// statement is still running, as `SAFieldRemovalTask` does.
final class SAMultiDatabaseQueryCancellation: NSObject {

    private static let initialRetryDelay: TimeInterval = 0.025
    private static let maximumRetryDelay: TimeInterval = 1

    private let lock = NSLock()
    private let retryQueue = DispatchQueue(label: "com.sequel-ace.multi-database-query-cancellation", qos: .userInitiated)
    private let cancelStatement: () -> Void
    private var cancelled = false
    private var statementIsAdmitted = false

    /// - Parameter cancelStatement: Asks the connection to stop its statement.
    ///   Called on a background queue, and must not call back into this object.
    init(cancelStatement: @escaping () -> Void) {
        self.cancelStatement = cancelStatement
        super.init()
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    /// The caller asks the connection to stop right after this returns, so only
    /// the repeats are made here.
    @objc func cancel() {
        lock.withLock { cancelled = true }
        scheduleRetry(after: Self.initialRetryDelay)
    }

    /// Runs a statement unless the run was stopped, checking and admitting it in
    /// one step.
    /// - Returns: The statement's result, or nil if it was not run.
    func runUnlessCancelled<T>(_ statement: () -> T) -> T? {
        let admitted = lock.withLock { () -> Bool in
            statementIsAdmitted = !cancelled
            return statementIsAdmitted
        }
        guard admitted else { return nil }
        defer { lock.withLock { statementIsAdmitted = false } }
        return statement()
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retryQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            // Held while asking, so the statement can't end and hand the
            // connection to other work that would be stopped in its place.
            let isStillRunning = lock.withLock { () -> Bool in
                if self.statementIsAdmitted { self.cancelStatement() }
                return self.statementIsAdmitted
            }
            if isStillRunning {
                scheduleRetry(after: min(delay * 2, Self.maximumRetryDelay))
            }
        }
    }
}

// MARK: - Selection

final class SAMultiDatabasePickerModel: ObservableObject {

    let plan: SAMultiDatabaseQueryPlan
    let databases: [String]
    let currentDatabase: String?

    @Published var filter = ""
    @Published private(set) var selection: Set<String> = []
    @Published var continueOnFailure = false

    init(plan: SAMultiDatabaseQueryPlan, databases: [String], currentDatabase: String?) {
        self.plan = plan
        self.databases = databases
        self.currentDatabase = currentDatabase
    }

    /// Same matching as the toolbar's searchable database picker.
    var visibleDatabases: [String] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.isEmpty == false else { return databases }
        return databases.filter {
            $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
        }
    }

    /// In list order, and including ticked databases the filter hides.
    var selectedDatabases: [String] {
        databases.filter(selection.contains)
    }

    /// Bound by key path from each row's checkbox.
    subscript(isSelected database: String) -> Bool {
        get { selection.contains(database) }
        set {
            if newValue {
                selection.insert(database)
            } else {
                selection.remove(database)
            }
        }
    }

    /// Both act on the filtered list only, so "filter, Select All" picks a group.
    func selectAllVisible() {
        selection.formUnion(visibleDatabases)
    }

    func deselectAllVisible() {
        selection.subtract(visibleDatabases)
    }
}
