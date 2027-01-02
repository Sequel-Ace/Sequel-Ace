//  SAJSONValueDetector.swift
//  Sequel Ace
//
//  Detects JSON values stored in columns that are not declared with MySQL's JSON
//  type (issue #2514).
//

import Foundation

/// Decides whether a field value should be presented on the field editor's JSON segment.
///
/// `SPFieldEditorController` recognizes MySQL's JSON column type from the field type, but JSON is
/// just as often kept in a plain text column - MariaDB's `longtext ... CHECK (json_valid(<column>))`,
/// for instance - where the column type carries no hint at all. Sniffing the value covers those.
@objc final class SAJSONValueDetector: NSObject {
    /// Values longer than this are not sniffed, so that opening the field editor on a large blob
    /// does not pay for a full JSON parse it is unlikely to need.
    private static let maximumDetectableByteCount = 5 * 1024 * 1024

    /// Returns whether `value` is a JSON object or array.
    ///
    /// Top-level scalars (`42`, `"text"`, `true`, `null`) are deliberately not treated as JSON.
    /// They are indistinguishable from ordinary column values, and the JSON segment rejects them
    /// too, because it parses without `NSJSONReadingFragmentsAllowed`.
    @objc static func isJSONContainer(_ value: String?) -> Bool {
        guard let value = value, !value.isEmpty, value.utf8.count <= maximumDetectableByteCount else { return false }

        // Cheap rejection before parsing: JSON containers can only start with these. A byte order mark
        // is skipped too, since JSONSerialization accepts one ahead of the container.
        guard let firstCharacter = value.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }),
              firstCharacter == "{" || firstCharacter == "[" else { return false }

        guard let data = value.data(using: .utf8) else { return false }

        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    /// Returns whether the field editor should auto-select the read-only JSON segment on open.
    ///
    /// The JSON segment displays a read-only (`editable="NO"`) formatted preview (`jsonTextView`),
    /// whereas editable fields must remain on the editable text segment (`editTextView`) so users
    /// can edit immediately without losing validation, undo, or original formatting (issue #2838).
    /// Non-editable fields still auto-select the JSON segment when `value` is a JSON container
    /// (and, for raw `NSData`, decodes identically as UTF-8, matching the JSON segment's parser).
    @objc(shouldSelectJSONSegmentForValue:isEditable:rawData:)
    static func shouldSelectJSONSegment(for value: String?, isEditable: Bool, rawData: Data? = nil) -> Bool {
        guard !isEditable, isJSONContainer(value) else { return false }

        if let rawData = rawData, String(data: rawData, encoding: .utf8) != value {
            return false
        }

        return true
    }
}
