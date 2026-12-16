//
//  SAJSONExporter.swift
//  Sequel Ace
//
//  Copyright © 2026 Sequel-Ace. All rights reserved.
//

import Foundation

/// Delegate of `SAJSONExporter`; SPExportController implements it. Every method is called on the main thread.
@objc protocol SAJSONExporterDelegate: NSObjectProtocol {
    func jsonExportProcessWillBegin(_ exporter: SAJSONExporter)
    func jsonExportProcessComplete(_ exporter: SAJSONExporter)
    func jsonExportProcessProgressUpdated(_ exporter: SAJSONExporter)
    func jsonExportProcessWillBeginWritingData(_ exporter: SAJSONExporter)
    @objc(cancelExportForFile:) func cancelExport(forFile fileName: String)
}

/// Exports a table, or a query / filtered result, as a JSON array of objects keyed by column name.
/// The JSON text itself is built by `SAJSONExportFormatter`; this class fetches the rows and writes them.
@objcMembers final class SAJSONExporter: SPExporter, @unchecked Sendable {

    weak var delegate: SAJSONExporterDelegate?

    /// Rows to export, the first row being the column names. `nil` for a table export.
    ///
    /// The cells must be raw — `NSNull` for NULL and the server's `Data` for bytes — as the query
    /// and filtered sources' raw-cell producers deliver them. Display rows have already turned
    /// both into text, which base64 cannot undo.
    var jsonDataArray: [Any]?

    /// Per-column field definitions for a data-array export — the custom-query result store's or the
    /// table metadata's, both of which carry `typegrouping` and the ZEROFILL flag. They keep text
    /// columns as strings even when their values read as numbers. `nil` for a table export (the
    /// streaming result supplies its own definitions) or when the source provides none; strings then
    /// stay strings.
    var jsonColumnDefinitions: [[String: Any]]?

    /// The table to export when `jsonDataArray` is `nil`.
    var jsonTableName: String?

    var jsonPrettyPrint = true

    /// Write this table's array as a member of a top-level object keyed by table name, for several
    /// tables sharing one file. The exporters sharing a file run one after another, so the first
    /// opens the object and the last closes it.
    var jsonKeyByTableName = false
    var jsonIsFirstTableInFile = true
    var jsonIsLastTableInFile = true

    /// Why the table could not be read in full, or `nil`. Set before `jsonExportProcessComplete`
    /// is called. The file is still one valid JSON document, so the controller must show this.
    private(set) var jsonExportError: String?

    init(delegate: SAJSONExporterDelegate) {
        self.delegate = delegate
        super.init()
    }

    override func exportOperation() {
        let dataArray = jsonDataArray
        let tableName = jsonTableName ?? ""

        if let dataArray {
            if dataArray.isEmpty { return }
        } else if tableName.isEmpty || (databaseName ?? "").isEmpty {
            return
        }

        notifyDelegate { $0.jsonExportProcessWillBegin(self) }
        exportProcessIsRunning = true

        var streamingResult: SPMySQLStreamingResult?
        let fieldNames: [String]
        var numericColumns: [Bool]?
        var characterSets: [Int] = []
        var byteColumns: [Bool] = []
        let totalRows: Int

        if let dataArray {
            fieldNames = ((dataArray.first as? [Any]) ?? []).map { "\($0)" }
            totalRows = dataArray.count - 1
            // The rows still hold the server's bytes, so they need the same character set metadata
            // the streamed rows below get to tell a binary column from a text one.
            let definitions = jsonColumnDefinitions ?? []
            numericColumns = SAJSONExportFormatter.numericColumnFlags(definitions)
            characterSets = SAJSONExportFormatter.characterSetNumbers(definitions)
            byteColumns = SAJSONExportFormatter.byteColumnFlags(definitions)
        } else {
            let quotedTableName = (tableName as NSString).backtickQuoted() ?? tableName
            let count = connection.getFirstField(fromQuery: "SELECT COUNT(1) FROM \(quotedTableName)", assertingDatabase: databaseName)
            totalRows = (count as? NSString)?.integerValue ?? (count as? NSNumber)?.intValue ?? 0

            streamingResult = connection.streamingQueryString("SELECT * FROM \(quotedTableName)",
                                                              useLowMemoryBlockingStreaming: exportUsingLowMemoryBlockingStreaming,
                                                              assertingDatabase: databaseName) as? SPMySQLStreamingResult
            if streamingResult == nil || connection.queryErrored() {
                // Read the error before the result is let go: that unlocks the connection
                jsonExportError = SAJSONExportFormatter.tableReadFailure(tableName: tableName,
                                                                         queryErrored: true,
                                                                         serverMessage: connection.lastErrorMessage(),
                                                                         isConnected: connection.isConnected())
                streamingResult?.cancelLoad()
                streamingResult = nil
            }
            guard let streamingResult else {
                // Still write this table's empty array — a bare `[]` in a file of its own, or an
                // empty member when tables share a file — so the file is one valid JSON document
                // rather than empty or cut off between the other tables' opening and closing text
                let formatter = SAJSONExportFormatter(columnNames: [], numericColumns: nil, tableKey: jsonKeyByTableName ? tableName : nil, prettyPrint: jsonPrettyPrint)
                write(formatter.opening(isFirstInFile: jsonIsFirstTableInFile)
                      + formatter.closing(rowCount: 0, isLastInFile: jsonIsLastTableInFile))
                exportProcessIsRunning = false
                notifyDelegate { $0.jsonExportProcessComplete(self) }
                return
            }

            fieldNames = (streamingResult.fieldNames() as? [String]) ?? []
            // The result's own field types say which columns are numeric
            let fieldDefinitions = (streamingResult.fieldDefinitions() as? [[String: Any]]) ?? []
            numericColumns = SAJSONExportFormatter.numericColumnFlags(fieldDefinitions)
            characterSets = SAJSONExportFormatter.characterSetNumbers(fieldDefinitions)
        }

        let stringEncoding = String.Encoding(rawValue: connection.stringEncoding())
        let notLoadedMarker = NSLocalizedString("(not loaded)", comment: "value shown for hidden blob and text fields")

        let formatter = SAJSONExportFormatter(columnNames: fieldNames,
                                              numericColumns: numericColumns,
                                              tableKey: jsonKeyByTableName ? tableName : nil,
                                              prettyPrint: jsonPrettyPrint)

        write(formatter.opening(isFirstInFile: jsonIsFirstTableInFile))

        notifyDelegate { $0.jsonExportProcessWillBeginWritingData(self) }

        var rowsWritten = 0
        var lastProgressValue = 0.0

        while true {
            if exportOutputFile.fileHandleError != nil {
                let path = exportOutputFile.exportFilePath ?? ""
                onMainThreadSync { self.delegate?.cancelExport(forFile: path) }
                return
            }

            if isCancelled {
                if let streamingResult {
                    connection.cancelCurrentQuery()
                    streamingResult.cancelLoad()
                }
                return
            }

            let finished: Bool = autoreleasepool {
                let row: [Any]?
                if let dataArray {
                    row = rowsWritten < totalRows ? dataArray[rowsWritten + 1] as? [Any] : nil
                } else {
                    row = streamingResult?.getRowAsArray()
                }
                guard let row else { return true }

                // One pipeline for both sources: geometry as its WKT text, bytes decoded only
                // where their column is not really binary, everything else untouched.
                let cells = row.enumerated().map { column, cell -> Any in
                    if let geometry = cell as? SPMySQLGeometryData {
                        return geometry.wktString() as Any
                    }
                    // A column the definitions do not reach counts as binary, keeping its bytes.
                    let characterSet = column < characterSets.count
                        ? characterSets[column]
                        : SAJSONExportFormatter.binaryCharacterSetNumber
                    // A row store can hold an edited byte cell as text; a streamed row never does.
                    let bytes = SAJSONExportFormatter.byteCell(cell,
                                                               isByteColumn: column < byteColumns.count && byteColumns[column],
                                                               encoding: stringEncoding,
                                                               notLoadedMarker: notLoadedMarker)
                    return SAJSONExportFormatter.textCell(bytes, characterSetNumber: characterSet, encoding: stringEncoding)
                }
                write(formatter.row(cells, index: rowsWritten))
                return false
            }
            if finished { break }

            rowsWritten += 1

            if totalRows > 0 {
                let progress = Double(rowsWritten) * (exportMaxProgress / Double(totalRows))
                if progress > lastProgressValue {
                    exportProgressValue = progress
                    lastProgressValue = progress
                }
            }

            notifyDelegate { $0.jsonExportProcessProgressUpdated(self) }
        }

        // The rows also end when a fetch fails or the connection drops. Report that, so a
        // table cut short does not pass as a smaller one.
        if streamingResult != nil {
            jsonExportError = SAJSONExportFormatter.tableReadFailure(tableName: tableName,
                                                                     queryErrored: connection.queryErrored(),
                                                                     serverMessage: connection.lastErrorMessage(),
                                                                     isConnected: connection.isConnected())
        }

        write(formatter.closing(rowCount: rowsWritten, isLastInFile: jsonIsLastTableInFile))

        exportOutputFile.exportFileHandle.synchronizeFile()

        exportProcessIsRunning = false

        notifyDelegate { $0.jsonExportProcessComplete(self) }
    }

    // MARK: - Private

    /// Calls the delegate asynchronously on the main thread, like the ObjC exporters'
    /// `performSelectorOnMainThread:withObject:waitUntilDone:NO`. Like those, the block keeps the
    /// exporter alive until the delegate has seen it: the operation queue releases it as soon as
    /// `exportOperation` returns.
    private func notifyDelegate(_ call: @escaping (SAJSONExporterDelegate) -> Void) {
        DispatchQueue.main.async {
            guard let delegate = self.delegate else { return }
            call(delegate)
        }
    }

    private func onMainThreadSync(_ work: () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
    }
}
