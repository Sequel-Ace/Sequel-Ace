//
//  SAColumnHeaderAttributedString.swift
//  Sequel Ace
//
//  Copyright © 2026 Sequel-Ace. All rights reserved.
//

import AppKit

/// Builds attributed strings for table column headers with an explicit `.font`
/// attribute on every character run.
///
/// Leaving the splitting space between the column name and column type without
/// an explicit `.font` attribute makes AppKit resolve it from
/// `NSTableHeaderCell.font`. On a column's first draw that font is the app's
/// `headerFont`, and AppKit overwrites `cell.font` with the system header font
/// during that draw. Subsequent partial-strip redraws during horizontal
/// scrolling then lay out the separator with a different font, shifting the
/// baseline and tearing glyphs across the dirty-rect seam (#2832).
enum SAColumnHeaderAttributedString {
    static func headerFont(forTableFont tableFont: NSFont) -> NSFont {
        NSFontManager.shared.convert(tableFont, toSize: max(tableFont.pointSize * 0.75, 11.0))
    }

    static func make(
        columnName: String,
        columnType: String?,
        tableFont: NSFont,
        columnTypesVisible: Bool
    ) -> NSAttributedString {
        let headerFont = Self.headerFont(forTableFont: tableFont)

        guard columnTypesVisible, let columnType, !columnType.isEmpty else {
            return NSAttributedString(string: columnName, attributes: [.font: headerFont])
        }

        let attributedString = NSMutableAttributedString(string: columnName, attributes: [.font: headerFont])
        attributedString.append(
            NSAttributedString(string: NSString.columnHeaderSplittingSpace, attributes: [.font: headerFont])
        )

        let smallerHeaderFont = NSFontManager.shared.convert(headerFont, toSize: headerFont.pointSize * 0.75)
        attributedString.append(
            NSAttributedString(string: columnType, attributes: [.font: smallerHeaderFont, .foregroundColor: NSColor.gray])
        )
        return attributedString
    }
}
