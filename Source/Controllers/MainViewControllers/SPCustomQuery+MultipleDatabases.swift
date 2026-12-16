//
//  SPCustomQuery+MultipleDatabases.swift
//  Sequel Ace
//
//  The query editor's "Run on Multiple Databases..." action: reads the
//  statements from the editor, asks which databases to use, and runs them one
//  database at a time on the document's connection.
//

import AppKit
import SPMySQL

extension SPCustomQuery {

    // MARK: - IBAction

    @IBAction
    @objc(runOnMultipleDatabasesAction:)
    public func runOnMultipleDatabasesAction(_ sender: Any?) {
        guard let document = tableDocumentInstance,
              document.isWorking() == false,
              let connection = document.getConnection(),
              let window = document.parentWindowControllerWindow() else { return }

        let version = connection.serverMajorVersion() * 10000
            + connection.serverMinorVersion() * 100
            + connection.serverReleaseVersion()
        let isMariaDB = connection.serverVersionString()?.range(of: "mariadb", options: .caseInsensitive) != nil

        let plan: SAMultiDatabaseQueryPlan
        do {
            plan = try SAMultiDatabaseQueryPlan(
                queries: queriesForPrimaryRunAction(),
                serverVersion: Int(version),
                serverIsMariaDB: isMariaDB
            )
        } catch SAMultiDatabaseQueryPlan.PlanError.changesDatabase {
            NSAlert.createWarningAlert(
                title: NSLocalizedString("USE can't be run on multiple databases", comment: "multi-database query : alert title when the SQL contains a USE statement"),
                message: NSLocalizedString("Each statement runs in the databases you select, but a USE statement would switch to another one. Remove it and try again.", comment: "multi-database query : alert message when the SQL contains a USE statement"),
                callback: nil
            )
            return
        } catch {
            NSSound.beep()
            return
        }

        let model = SAMultiDatabasePickerModel(
            plan: plan,
            databases: document.allDatabaseNames() as? [String] ?? [],
            currentDatabase: document.database()
        )
        let controller = SAMultiDatabaseQueryWindowController(pickerModel: model) { [weak self] databases, continueOnFailure in
            self?.run(plan, on: databases, continueOnFailure: continueOnFailure)
        }
        controller.beginSheet(for: window)
    }

    /// What the Run button next to the menu would run: every query, the
    /// selected text, or the query at the caret.
    private func queriesForPrimaryRunAction() -> [String] {
        guard let editor = textView else { return [] }
        let text = editor.string as NSString
        let selectedRange = editor.selectedRange()

        let source: String
        if UserDefaults.standard.bool(forKey: SPQueryPrimaryControlRunsAll) {
            source = editor.string
        } else if selectedRange.length > 0 {
            source = text.safeSubstring(with: selectedRange) ?? ""
        } else {
            // Already a single query, which a custom DELIMITER may have let
            // contain semicolons, so it must not be split again.
            guard currentQueryRange.length > 0, NSMaxRange(currentQueryRange) <= text.length else { return [] }
            return [SPSQLParser.normaliseQuery(forExecution: text.substring(with: currentQueryRange))]
        }

        let parser = SPSQLParser(string: source)
        parser.setDelimiterSupport(true)
        let queries = parser.splitString(byCharacter: UInt16(UnicodeScalar(";").value)) as? [String] ?? []
        guard parser.containsCarriageReturns() else { return queries }
        return queries.map { SPSQLParser.normaliseQuery(forExecution: $0) }
    }

    // MARK: - Running

    private func run(_ plan: SAMultiDatabaseQueryPlan, on databases: [String], continueOnFailure: Bool) {
        // The sheet was open in between: the document may have started
        // something else or lost its connection.
        guard let document = tableDocumentInstance,
              document.isWorking() == false,
              let connection = document.getConnection() else {
            NSSound.beep()
            return
        }

        document.parentWindowControllerWindow()?.endEditing(for: nil)

        let cancellation = SAMultiDatabaseQueryCancellation { [weak connection] in
            connection?.cancelCurrentQuery()
        }
        document.startTask(withDescription: NSLocalizedString("Running query...", comment: "Running single query string"))
        document.enableTaskCancellation(
            withTitle: NSLocalizedString("Stop queries", comment: "Stop queries string"),
            callbackObject: cancellation,
            callbackFunction: #selector(SAMultiDatabaseQueryCancellation.cancel)
        )
        addHistoryEntry(plan.sql)

        Thread.detachNewThread {
            autoreleasepool {
                self.perform(
                    plan,
                    on: databases,
                    continueOnFailure: continueOnFailure,
                    cancellation: cancellation,
                    document: document,
                    connection: connection
                )
            }
        }
    }

    /// Runs on a background thread for the whole of the document's task.
    private func perform(
        _ plan: SAMultiDatabaseQueryPlan,
        on databases: [String],
        continueOnFailure: Bool,
        cancellation: SAMultiDatabaseQueryCancellation,
        document: SPDatabaseDocument,
        connection: SPMySQLConnection
    ) {
        let originalDatabase = document.database()
        postOnMain("SMySQLQueryWillBePerformed", object: document)

        // As for any custom query, never silently send a statement twice. The
        // console would name the document's database for every statement, so
        // they are logged here with the database they really run on.
        connection.retryQueriesOnConnectionFailure = false
        let delegateLogging = connection.delegateQueryLogging
        connection.delegateQueryLogging = false

        let results = SAMultiDatabaseQueryRunner.run(
            statements: plan.statements,
            on: databases,
            continueOnFailure: continueOnFailure,
            isCancelled: { cancellation.isCancelled },
            willRun: { database, index in
                let description = String(
                    format: NSLocalizedString("Running on “%1$@” (%2$ld of %3$ld)...", comment: "multi-database query : task description. $1 is the database, $2 its position, $3 the number of databases"),
                    database, index + 1, databases.count
                )
                DispatchQueue.main.async { document.setTaskDescription(description) }
            },
            execute: { statement, database in
                cancellation.runUnlessCancelled {
                    Self.execute(statement, on: database, document: document, connection: connection)
                } ?? .cancelled
            }
        )

        connection.delegateQueryLogging = delegateLogging
        connection.retryQueriesOnConnectionFailure = true

        // Other views expect the session to be in the document's database. If
        // it had none, or the run dropped it, show the one now selected instead.
        if originalDatabase.map({ connection.selectDatabase($0) }) != true {
            document.refreshCurrentDatabase()
        }

        if plan.mayChangeSchema || document.database() != originalDatabase {
            DispatchQueue.main.sync { document.setDatabases() }
            tablesListInstance?.updateTables(self)
        }

        postOnMain("SMySQLQueryHasBeenPerformed", object: document)
        SANotificationCenter.shared.postNotification(
            title: "Query Finished",
            body: SAMultiDatabaseQueryResultFormatter.summary(of: results)
        )
        document.endTask()

        DispatchQueue.main.async {
            guard let window = document.parentWindowControllerWindow() else { return }
            SAMultiDatabaseQueryWindowController(results: results).beginSheet(for: window)
        }
    }

    private static func execute(
        _ statement: String,
        on database: String,
        document: SPDatabaseDocument,
        connection: SPMySQLConnection
    ) -> SAMultiDatabaseStatementResult {
        let preferences = UserDefaults.standard
        let isLogging = preferences.bool(forKey: SPConsoleEnableLogging)
        if isLogging, preferences.bool(forKey: SPConsoleEnableCustomQueryLogging) {
            SPQueryController.shared().showMessage(inConsole: statement, connection: document.name(), database: database)
        }

        // The framework selects the database under the same lock that sends
        // the statement, and doesn't send it if that fails. Rows are drained
        // rather than stored, which also releases the connection.
        let result: SPMySQLStreamingResultStore? = connection.resultStore(
            fromQueryString: statement,
            assertingDatabaseContext: database
        )
        result?.cancelLoad()

        if connection.lastQueryWasCancelled { return .cancelled }

        if result == nil || connection.queryErrored() {
            // A statement refused before it was sent can leave no error behind.
            let message = (connection.queryErrored() ? connection.lastErrorMessage() : nil)
                ?? NSLocalizedString("The statement was not run because the connection is not available.", comment: "multi-database query results : shown when the connection was lost")
            if isLogging, preferences.bool(forKey: SPConsoleEnableErrorLogging) {
                SPQueryController.shared().showError(inConsole: message, connection: document.name(), database: database)
            }
            // Read first: the connection may have been restored since, or be
            // restored by asking whether it is connected.
            let lostConnection = SPMySQLConnection.isErrorIDConnectionError(connection.lastErrorID())
            return lostConnection || !connection.isConnected() ? .connectionLost(message: message) : .failure(message: message)
        }

        // All bits set means "not applicable", as after a result set.
        let affectedRows = connection.rowsAffectedByLastQuery()
        return .success(affectedRows: affectedRows == UInt64.max ? 0 : affectedRows)
    }

    private func postOnMain(_ name: String, object: Any) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Notification.Name(name), object: object)
        }
    }
}
