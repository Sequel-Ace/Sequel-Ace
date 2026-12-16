//
//  SAMultiDatabaseQueryWindowController.swift
//  Sequel Ace
//
//  The two sheets of "Run on Multiple Databases...": choosing the databases,
//  and the outcome per database once the run has finished. Progress and
//  cancellation in between use the document's normal task window.
//

import AppKit
import SwiftUI

// MARK: - Choosing databases

private struct SAMultiDatabasePickerView: View {

    @ObservedObject var model: SAMultiDatabasePickerModel
    let onRun: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NSLocalizedString("Run on Multiple Databases", comment: "multi-database query sheet : title"))
                .font(.headline)

            SAMultiDatabaseSQLPreview(sql: model.plan.sql)

            if model.plan.mayModifyData {
                Label(
                    NSLocalizedString("This can change data or structure in every database you select.", comment: "multi-database query sheet : warning shown for statements that are not read-only"),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
            }
            if model.plan.mayReturnRows {
                Text(NSLocalizedString("Rows returned by statements such as SELECT are not shown.", comment: "multi-database query sheet : note shown for statements that return rows"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                TextField(
                    NSLocalizedString("Search Databases", comment: "database picker : search field placeholder"),
                    text: $model.filter
                )
                .textFieldStyle(.roundedBorder)

                Button(NSLocalizedString("Select All", comment: "multi-database query sheet : tick every listed database")) {
                    model.selectAllVisible()
                }
                Button(NSLocalizedString("Deselect All", comment: "multi-database query sheet : untick every listed database")) {
                    model.deselectAllVisible()
                }
            }

            List(model.visibleDatabases, id: \.self) { database in
                Toggle(isOn: $model[isSelected: database]) {
                    HStack(spacing: 6) {
                        Text(database)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if database == model.currentDatabase {
                            Text(NSLocalizedString("(current)", comment: "multi-database query sheet : marks the document's selected database"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 200)
            .overlay {
                if model.visibleDatabases.isEmpty {
                    Text(NSLocalizedString("No Matching Databases", comment: "database picker : shown when the search matches no database"))
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(
                NSLocalizedString("Continue with the remaining databases if one fails", comment: "multi-database query sheet : checkbox"),
                isOn: $model.continueOnFailure
            )

            HStack {
                Spacer()
                Button(NSLocalizedString("Cancel", comment: "cancel button"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(runTitle, action: onRun)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selectedDatabases.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480, height: 540)
    }

    /// Counts ticked databases the search hides too, so they can't be run unnoticed.
    private var runTitle: String {
        let count = model.selectedDatabases.count
        switch count {
        case 0:
            return NSLocalizedString("Run", comment: "multi-database query sheet : run button while no database is selected")
        case 1:
            return NSLocalizedString("Run on 1 Database", comment: "multi-database query sheet : run button for one database")
        default:
            return String(
                format: NSLocalizedString("Run on %ld Databases", comment: "multi-database query sheet : run button for several databases"),
                count
            )
        }
    }
}

private struct SAMultiDatabaseSQLPreview: View {

    let sql: String

    var body: some View {
        ScrollView {
            Text(sql)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(height: 100)
        .background(Color(nsColor: .textBackgroundColor))
        .border(Color(nsColor: .separatorColor))
    }
}

// MARK: - Results

private struct SAMultiDatabaseResultsView: View {

    let results: [SAMultiDatabaseQueryResult]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(SAMultiDatabaseQueryResultFormatter.summary(of: results))
                .font(.headline)

            List(results) { result in
                SAMultiDatabaseResultRow(result: result)
            }
            .listStyle(.bordered)

            HStack {
                Spacer()
                Button(NSLocalizedString("Close", comment: "close button"), action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 400)
    }
}

private struct SAMultiDatabaseResultRow: View {

    let result: SAMultiDatabaseQueryResult

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol.name)
                .foregroundStyle(symbol.color)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.database)
                Text(SAMultiDatabaseQueryResultFormatter.detail(of: result))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private var symbol: (name: String, color: Color) {
        switch result.outcome {
        case .succeeded:
            return ("checkmark.circle.fill", .green)
        case .failed:
            return ("xmark.octagon.fill", .red)
        case .cancelled:
            return ("stop.circle.fill", .orange)
        case .notRun:
            return ("minus.circle", .secondary)
        }
    }
}

// MARK: - Sheets

@MainActor
@objc final class SAMultiDatabaseQueryWindowController: NSWindowController {

    /// The sheet for choosing databases. `onRun` is called once it has closed.
    init(pickerModel: SAMultiDatabasePickerModel, onRun: @escaping ([String], Bool) -> Void) {
        super.init(window: Self.makePanel())
        window?.contentView = NSHostingView(rootView: SAMultiDatabasePickerView(
            model: pickerModel,
            onRun: { [weak self] in
                self?.finish()
                onRun(pickerModel.selectedDatabases, pickerModel.continueOnFailure)
            },
            onCancel: { [weak self] in self?.finish() }
        ))
    }

    init(results: [SAMultiDatabaseQueryResult]) {
        super.init(window: Self.makePanel())
        window?.contentView = NSHostingView(rootView: SAMultiDatabaseResultsView(
            results: results,
            onClose: { [weak self] in self?.finish() }
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The completion block retains the controller for the sheet's lifetime.
    func beginSheet(for parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window) { _ in
            withExtendedLifetime(self) {}
        }
    }

    private func finish() {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 540),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = NSLocalizedString("Run on Multiple Databases", comment: "multi-database query sheet : title")
        panel.isReleasedWhenClosed = false
        return panel
    }
}
