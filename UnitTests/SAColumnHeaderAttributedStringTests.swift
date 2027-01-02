//
//  SAColumnHeaderAttributedStringTests.swift
//  Unit Tests
//
//  Copyright © 2026 Sequel-Ace. All rights reserved.
//

import AppKit
import XCTest

final class SAColumnHeaderAttributedStringTests: XCTestCase {

    private let testFonts: [(name: String, font: NSFont)] = {
        var fonts: [(String, NSFont)] = [
            ("system-13", NSFont.systemFont(ofSize: 13)),
            ("system-24", NSFont.systemFont(ofSize: 24)),
        ]
        for candidate in ["Menlo", "Helvetica", "Arial", "CourierNewPSMT", "LucidaGrande"] {
            if let font = NSFont(name: candidate, size: 13) {
                fonts.append((candidate, font))
            }
        }
        if let largeMenlo = NSFont(name: "Menlo", size: 24) {
            fonts.append(("Menlo-24", largeMenlo))
        }
        return fonts
    }()

    private let testColumnNames = ["status", "状态"]

    // MARK: - Attribute completeness

    func testEveryRunHasExplicitFontWhenColumnTypesVisible() {
        for (name, tableFont) in testFonts {
            let expectedHeaderFont = SAColumnHeaderAttributedString.headerFont(forTableFont: tableFont)
            for columnName in testColumnNames {
                let attr = SAColumnHeaderAttributedString.make(
                    columnName: columnName,
                    columnType: "TINYINT",
                    tableFont: tableFont,
                    columnTypesVisible: true
                )

                XCTAssertEqual(attr.string, "\(columnName)\(NSString.columnHeaderSplittingSpace)TINYINT", "font=\(name), name=\(columnName)")

                attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
                    let substring = (attr.string as NSString).substring(with: range)
                    let font = attrs[.font] as? NSFont
                    XCTAssertNotNil(font, "Missing explicit .font for substring '\(substring)' (range \(range)) with tableFont=\(name), name=\(columnName)")
                    if substring == NSString.columnHeaderSplittingSpace {
                        XCTAssertEqual(font, expectedHeaderFont, "Splitting space font should match headerFont for \(name), name=\(columnName)")
                    }
                }
            }
        }
    }

    func testAboveFloorTableFontScalesHeaderAndTypeFontsExplicitly() {
        let tableFont = NSFont(name: "Menlo", size: 24) ?? NSFont.systemFont(ofSize: 24)
        let expectedHeaderFont = NSFontManager.shared.convert(tableFont, toSize: 18.0)
        let expectedTypeFont = NSFontManager.shared.convert(expectedHeaderFont, toSize: 13.5)

        let attr = SAColumnHeaderAttributedString.make(
            columnName: "状态",
            columnType: "TINYINT",
            tableFont: tableFont,
            columnTypesVisible: true
        )

        XCTAssertEqual(expectedHeaderFont.pointSize, 18.0, accuracy: 0.01)
        XCTAssertEqual(expectedTypeFont.pointSize, 13.5, accuracy: 0.01)

        var runs: [(String, NSFont?)] = []
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
            runs.append(((attr.string as NSString).substring(with: range), attrs[.font] as? NSFont))
        }

        XCTAssertEqual(runs.map(\.0), ["状态\(NSString.columnHeaderSplittingSpace)", "TINYINT"])
        XCTAssertEqual(runs[0].1, expectedHeaderFont)
        XCTAssertEqual(runs[1].1, expectedTypeFont)
    }

    func testEveryRunHasExplicitFontWhenColumnTypesHiddenOrMissing() {
        let tableFont = NSFont(name: "Menlo", size: 13) ?? NSFont.systemFont(ofSize: 13)
        let expectedHeaderFont = SAColumnHeaderAttributedString.headerFont(forTableFont: tableFont)

        for (type, visible) in [("TINYINT", false), (nil, true), ("", true)] as [(String?, Bool)] {
            let attr = SAColumnHeaderAttributedString.make(
                columnName: "login_count",
                columnType: type,
                tableFont: tableFont,
                columnTypesVisible: visible
            )

            XCTAssertEqual(attr.string, "login_count")
            attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
                XCTAssertEqual(
                    attrs[.font] as? NSFont,
                    expectedHeaderFont,
                    "Expected headerFont for range \(range) with type=\(String(describing: type)), visible=\(visible)"
                )
            }
        }
    }

    // MARK: - Deterministic rendering regression (#2832)

    func testHeaderDrawingIsIdenticalAcrossRepeatedAndPartialRedraws() {
        let heights: [CGFloat] = [17, 20, 28]
        let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

        for (fontName, tableFont) in testFonts {
            let headerFont = SAColumnHeaderAttributedString.headerFont(forTableFont: tableFont)
            for appearanceName in appearances {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                for isSorted in [false, true] {
                    for height in heights {
                        let fullRect = NSRect(x: 0, y: 0, width: 180, height: height)
                        let size = NSSize(width: 180, height: height)
                        let empty = makeHeaderView(
                            attributedTitle: NSAttributedString(string: ""),
                            headerFont: headerFont,
                            width: 180,
                            height: height,
                            sorted: isSorted
                        )
                        let emptyDraw = withExtendedLifetime(empty.tableView) {
                            renderHeader(
                                empty.headerView,
                                rects: [fullRect],
                                size: size,
                                appearance: appearance
                            )
                        }

                        for columnName in testColumnNames {
                            for columnTypesVisible in [true, false] {
                                autoreleasepool {
                                    let attr = SAColumnHeaderAttributedString.make(
                                        columnName: columnName,
                                        columnType: "TINYINT",
                                        tableFont: tableFont,
                                        columnTypesVisible: columnTypesVisible
                                    )

                                    let full = makeHeaderView(
                                        attributedTitle: attr,
                                        headerFont: headerFont,
                                        width: 180,
                                        height: height,
                                        sorted: isSorted
                                    )
                                    let (firstDraw, secondDraw) = withExtendedLifetime(full.tableView) {
                                        (
                                            renderHeader(
                                                full.headerView,
                                                rects: [fullRect],
                                                size: size,
                                                appearance: appearance
                                            ),
                                            renderHeader(
                                                full.headerView,
                                                rects: [fullRect],
                                                size: size,
                                                appearance: appearance
                                            )
                                        )
                                    }

                                    let contentDiff = pixelDiffCount(firstDraw, emptyDraw)
                                    XCTAssertGreaterThan(
                                        contentDiff,
                                        0,
                                        "Header rendered identically to an empty title (font=\(fontName), name=\(columnName), appearance=\(appearanceName.rawValue), types=\(columnTypesVisible), sorted=\(isSorted), h=\(height))"
                                    )

                                    let repeatDiff = pixelDiffCount(firstDraw, secondDraw)
                                    XCTAssertEqual(
                                        repeatDiff,
                                        0,
                                        "Vertical shift between draw #1 and draw #2 (font=\(fontName), name=\(columnName), appearance=\(appearanceName.rawValue), types=\(columnTypesVisible), sorted=\(isSorted), h=\(height)): \(repeatDiff) differing px"
                                    )

                                    let split = makeHeaderView(
                                        attributedTitle: attr,
                                        headerFont: headerFont,
                                        width: 180,
                                        height: height,
                                        sorted: isSorted
                                    )
                                    // Simulate horizontal scroll exposing the right half of the title after the left half was already drawn.
                                    let partialDraw = withExtendedLifetime(split.tableView) {
                                        renderHeader(
                                            split.headerView,
                                            rects: [
                                                NSRect(x: 0, y: 0, width: 28, height: height),
                                                NSRect(x: 28, y: 0, width: 152, height: height),
                                            ],
                                            size: size,
                                            appearance: appearance
                                        )
                                    }
                                    let tearDiff = pixelDiffCount(firstDraw, partialDraw)
                                    XCTAssertEqual(
                                        tearDiff,
                                        0,
                                        "Torn header between full draw and split strip draw (font=\(fontName), name=\(columnName), appearance=\(appearanceName.rawValue), types=\(columnTypesVisible), sorted=\(isSorted), h=\(height)): \(tearDiff) differing px"
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func makeHeaderView(
        attributedTitle: NSAttributedString,
        headerFont: NSFont,
        width: CGFloat,
        height: CGFloat,
        sorted: Bool
    ) -> (tableView: NSTableView, headerView: NSTableHeaderView) {
        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        tableView.style = .plain
        let headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        tableView.headerView = headerView

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("0"))
        column.headerCell.lineBreakMode = .byTruncatingTail
        column.headerCell.alignment = .left
        column.headerCell.font = headerFont
        column.headerCell.attributedStringValue = attributedTitle
        column.width = width
        tableView.addTableColumn(column)

        if sorted {
            tableView.highlightedTableColumn = column
            tableView.setIndicatorImage(NSImage(named: "NSAscendingSortIndicator"), in: column)
        }

        tableView.tile()
        headerView.setFrameSize(NSSize(width: width, height: height))
        return (tableView, headerView)
    }

    private func renderHeader(
        _ headerView: NSTableHeaderView,
        rects: [NSRect],
        size: NSSize,
        appearance: NSAppearance
    ) -> NSBitmapImageRep {
        let scale = 2
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        bitmap.size = size

        let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        appearance.performAsCurrentDrawingAppearance {
            let background: NSColor = appearance.name == .darkAqua ? .windowBackgroundColor : .white
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
            for rect in rects {
                graphicsContext.saveGraphicsState()
                NSBezierPath(rect: rect).addClip()
                headerView.draw(rect)
                graphicsContext.restoreGraphicsState()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private func pixelDiffCount(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Int {
        guard lhs.pixelsWide == rhs.pixelsWide,
              lhs.pixelsHigh == rhs.pixelsHigh,
              lhs.bitsPerSample == 8,
              rhs.bitsPerSample == 8,
              lhs.samplesPerPixel == rhs.samplesPerPixel,
              lhs.samplesPerPixel >= 3,
              !lhs.isPlanar,
              !rhs.isPlanar,
              let lhsData = lhs.bitmapData,
              let rhsData = rhs.bitmapData else {
            return Int.max
        }

        let width = lhs.pixelsWide
        let height = lhs.pixelsHigh
        let samples = lhs.samplesPerPixel
        let lhsStride = lhs.bytesPerRow
        let rhsStride = rhs.bytesPerRow
        var diffCount = 0

        for y in 0..<height {
            let lhsRow = y * lhsStride
            let rhsRow = y * rhsStride
            for x in 0..<width {
                let lhsOffset = lhsRow + x * samples
                let rhsOffset = rhsRow + x * samples
                let dr = abs(Int(lhsData[lhsOffset]) - Int(rhsData[rhsOffset]))
                let dg = abs(Int(lhsData[lhsOffset + 1]) - Int(rhsData[rhsOffset + 1]))
                let db = abs(Int(lhsData[lhsOffset + 2]) - Int(rhsData[rhsOffset + 2]))
                if max(dr, max(dg, db)) > 2 {
                    diffCount += 1
                }
            }
        }
        return diffCount
    }
}
