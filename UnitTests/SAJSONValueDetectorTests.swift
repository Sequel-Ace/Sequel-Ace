//  SAJSONValueDetectorTests.swift
//  Sequel Ace
//
//  Tests for detecting JSON values stored in columns that are not declared with
//  MySQL's JSON type (issue #2514).
//

import XCTest

final class SAJSONValueDetectorTests: XCTestCase {

    /// Verifies a JSON object is detected as a container.
    func testDetectsJSONObject() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer(#"{"a":1,"b":"two"}"#))
    }

    /// Verifies a JSON array is detected as a container.
    func testDetectsJSONArray() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer(#"[1,2,3]"#))
    }

    /// Verifies leading whitespace and newlines do not prevent detection.
    func testDetectsPrettyPrintedJSONWithLeadingWhitespace() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer("\n  {\n    \"a\" : 1\n  }\n"))
    }

    /// Verifies a leading byte order mark does not prevent detection, as JSONSerialization accepts it.
    func testDetectsJSONWithLeadingByteOrderMark() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer("\u{FEFF}{\"a\":1}"))
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer("\u{FEFF}[1,2]"))
    }

    /// Verifies containers nested inside containers are detected.
    func testDetectsNestedContainers() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer(#"{"rows":[{"id":1},{"id":2}],"total":2}"#))
    }

    /// Verifies non-ASCII content does not prevent detection.
    func testDetectsUnicodeContent() {
        XCTAssertTrue(SAJSONValueDetector.isJSONContainer(#"{"name":"Ünïcødé ✅"}"#))
    }

    /// Verifies top-level scalars are rejected.
    ///
    /// They are valid JSON fragments but indistinguishable from ordinary column
    /// values, and the JSON segment rejects them too because it parses without
    /// `NSJSONReadingFragmentsAllowed`.
    func testRejectsTopLevelScalars() {
        for scalar in ["42", "-1.5", #""text""#, "true", "false", "null"] {
            XCTAssertFalse(SAJSONValueDetector.isJSONContainer(scalar), "should reject \(scalar)")
        }
    }

    /// Verifies values that only look like JSON are rejected.
    func testRejectsMalformedJSON() {
        for malformed in [#"{"a":}"#, #"{"a":1"#, "[1,2,", #"{'a':1}"#] {
            XCTAssertFalse(SAJSONValueDetector.isJSONContainer(malformed), "should reject \(malformed)")
        }
    }

    /// Verifies ordinary prose is rejected.
    func testRejectsPlainText() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer("Lorem ipsum dolor sit amet"))
    }

    /// Verifies PHP serialized values are rejected, since they have their own editor.
    func testRejectsPHPSerializedValue() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer(#"a:2:{s:1:"a";i:1;s:1:"b";i:2;}"#))
    }

    /// Verifies well-known text is rejected, as the geometry branch puts WKT into the text view.
    func testRejectsWellKnownText() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer("POLYGON((0 0,10 0,10 10,0 10,0 0))"))
    }

    /// Verifies hex strings are rejected, as the binary branch renders values that way.
    func testRejectsHexString() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer("0x5B315D"))
    }

    /// Verifies empty and whitespace-only values are rejected.
    func testRejectsEmptyAndWhitespaceOnlyValues() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer(""))
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer("   \n\t "))
    }

    /// Verifies a nil value is rejected rather than trapping.
    func testRejectsNil() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer(nil))
    }

    /// Verifies a value that merely opens with a brace is still parsed before being claimed.
    func testRejectsBraceLeadingNonJSON() {
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer("{this is not json}"))
    }

    /// Verifies values beyond the sniff size limit are rejected without being parsed.
    func testRejectsValuesBeyondTheSizeLimit() {
        let oversized = "[\"" + String(repeating: "a", count: 5 * 1024 * 1024) + "\"]"
        XCTAssertFalse(SAJSONValueDetector.isJSONContainer(oversized))
    }

    // MARK: - Auto-selection policy (issues #2514 and #2838)

    /// Verifies editable fields stay on the editable text segment instead of switching to the
    /// read-only JSON preview segment (issue #2838).
    func testDoesNotAutoSelectJSONSegmentForEditableField() {
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: #"{"a":1}"#, isEditable: true))
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: #"[1,2,3]"#, isEditable: true))
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: "{\n  \"a\" : 1\n}", isEditable: true))
    }

    /// Verifies editable blob/text fields backed by UTF-8 raw data also stay on the editable text segment.
    func testDoesNotAutoSelectJSONSegmentForEditableUTF8RawData() {
        let json = #"{"a":1}"#
        let utf8Data = Data(json.utf8)
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: json, isEditable: true, rawData: utf8Data))
    }

    /// Verifies read-only fields containing JSON still auto-select the JSON segment (issue #2514).
    func testAutoSelectsJSONSegmentForReadOnlyJSONField() {
        XCTAssertTrue(SAJSONValueDetector.shouldSelectJSONSegment(for: #"{"a":1}"#, isEditable: false))
        XCTAssertTrue(SAJSONValueDetector.shouldSelectJSONSegment(for: #"[1,2,3]"#, isEditable: false))
    }

    /// Verifies read-only raw data auto-selects the JSON segment only when UTF-8 decoding matches.
    func testAutoSelectsJSONSegmentForReadOnlyRawDataMatchingUTF8Only() {
        let utf8JSON = #"{"name":"café"}"#
        let utf8Data = Data(utf8JSON.utf8)
        XCTAssertTrue(SAJSONValueDetector.shouldSelectJSONSegment(for: utf8JSON, isEditable: false, rawData: utf8Data))

        let latin1Data = utf8JSON.data(using: .isoLatin1)!
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: utf8JSON, isEditable: false, rawData: latin1Data))
    }

    /// Verifies read-only non-JSON values do not auto-select the JSON segment.
    func testDoesNotAutoSelectJSONSegmentForReadOnlyNonJSONField() {
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: "plain text", isEditable: false))
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: "42", isEditable: false))
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: #"{"broken":}"#, isEditable: false))
        XCTAssertFalse(SAJSONValueDetector.shouldSelectJSONSegment(for: nil, isEditable: false))
    }
}
