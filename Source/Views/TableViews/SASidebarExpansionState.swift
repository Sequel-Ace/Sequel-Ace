import Foundation

/// Shared expansion and request state for sidebar entries, independent of AppKit and database types.
final class SASidebarExpansionState {
    private struct SAExpansion {
        let requestID = UUID()
        var labels: [String]
    }

    private let loadingLabel: String
    private let unavailableLabel: String
    private var expansions: [String: SAExpansion] = [:]

    init(loadingLabel: String, unavailableLabel: String) {
        self.loadingLabel = loadingLabel
        self.unavailableLabel = unavailableLabel
    }

    var isEmpty: Bool { expansions.isEmpty }

    func isExpanded(_ object: String) -> Bool { expansions[object] != nil }

    func labels(for object: String) -> [String]? { expansions[object]?.labels }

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
        guard expanded else {
            expansions.removeValue(forKey: object)
            didChange()
            return
        }

        let expansion = SAExpansion(labels: [loadingLabel])
        let started = startRequest { [weak self] labels in
            // A collapse, reopen or reset invalidates this request, even for the same object name.
            guard let self, self.expansions[object]?.requestID == expansion.requestID else { return }
            self.expansions[object]?.labels = labels ?? [self.unavailableLabel]
            didChange()
        }
        // A busy controller can refuse the lookup; it must not leave a loading row behind.
        if started {
            expansions[object] = expansion
            didChange()
        }
    }
}
