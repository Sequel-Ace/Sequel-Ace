import Foundation

/// Shared expansion and request state for sidebar entries, independent of AppKit and database types.
final class SASidebarExpansionState {
    private struct SAExpansion {
        let requestID = UUID()
        var labels: [String]
    }

    private let loadingLabel: String
    private let unavailableLabel: String
    // MySQL identifiers can differ in UTF-8 bytes even when Swift Strings compare equal.
    private var expansions: [Data: SAExpansion] = [:]

    init(loadingLabel: String, unavailableLabel: String) {
        self.loadingLabel = loadingLabel
        self.unavailableLabel = unavailableLabel
    }

    var isEmpty: Bool { expansions.isEmpty }

    func isExpanded(_ object: String) -> Bool { expansions[Data(object.utf8)] != nil }

    func labels(for object: String) -> [String]? { expansions[Data(object.utf8)]?.labels }

    func accessibilityValue(for object: String, objectType: Int) -> String? {
        // SPTableTypeTable = 0 and SPTableTypeView = 1; keep in sync with SPConstants.h.
        guard objectType == 0 || objectType == 1, let labels = labels(for: object) else { return nil }
        return ([object] + labels).joined(separator: ", ")
    }

    func reset() { expansions.removeAll() }

    static func requestedExpansion(keyCode: UInt16, hasModifiers: Bool, selectedRowCount: Int) -> Bool? {
        guard !hasModifiers, selectedRowCount == 1 else { return nil }
        switch keyCode {
        case 124: return true // Right opens.
        case 123: return false // Left closes.
        default: return nil
        }
    }

    /// Accepted requests complete asynchronously on the main queue, as the document's lookup does.
    func setExpanded(_ expanded: Bool, for object: String,
                     startRequest: (@escaping ([String]?) -> Void) -> Bool,
                     didChange: @escaping () -> Void) {
        guard expanded != isExpanded(object) else { return }
        let key = Data(object.utf8)
        guard expanded else {
            expansions.removeValue(forKey: key)
            didChange()
            return
        }

        let expansion = SAExpansion(labels: [loadingLabel])
        let started = startRequest { [weak self] labels in
            // A collapse, reopen or reset invalidates this request, even for the same object name.
            guard let self, self.expansions[key]?.requestID == expansion.requestID else { return }
            self.expansions[key]?.labels = labels ?? [self.unavailableLabel]
            didChange()
        }
        // A busy controller can refuse the lookup; it must not leave a loading row behind.
        if started {
            expansions[key] = expansion
            didChange()
        }
    }
}
