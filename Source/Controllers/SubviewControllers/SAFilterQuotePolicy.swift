import Foundation

/// Owns the quote-list preference and the per-rule choice without depending on the rule editor.
@objc public final class SAFilterQuotePolicy: NSObject {
    private static let preferenceKey = "SAQuoteEachFilterValue"
    private static let serializedKey = "quoteEachValue"
    private let defaults: UserDefaults

    @objc public override convenience init() {
        self.init(defaults: .standard)
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
    }

    /// nil means the rule does not offer the option; false is an eligible, unchecked rule.
    @objc(initialChoiceForEligibleRule:)
    public func initialChoice(forEligibleRule eligible: Bool) -> NSNumber? {
        eligible ? NSNumber(value: defaults.bool(forKey: Self.preferenceKey)) : nil
    }

    @discardableResult
    @objc(recordChoice:)
    public func recordChoice(_ checked: Bool) -> NSNumber {
        defaults.set(checked, forKey: Self.preferenceKey)
        return NSNumber(value: checked)
    }

    @objc(choice:preservingPreviousChoice:)
    public static func choice(_ current: NSNumber?, preservingPreviousChoice previous: NSNumber?) -> NSNumber? {
        guard current != nil else { return nil }
        return previous ?? current
    }

    @objc(storeChecked:inSerializedFilter:)
    public static func store(checked: Bool, inSerializedFilter filter: NSMutableDictionary) {
        // Keep the existing wire format: unchecked rules omit the key.
        if checked { filter[serializedKey] = true }
    }

    @objc(restoredChoiceFromFilter:eligible:)
    public static func restoredChoice(fromFilter filter: NSDictionary, eligible: Bool) -> NSNumber? {
        // Legacy rules with no key restore as unchecked, independently of the current default.
        eligible ? NSNumber(value: isEnabled(inSerializedFilter: filter)) : nil
    }

    @objc(isEnabledInSerializedFilter:)
    public static func isEnabled(inSerializedFilter filter: NSDictionary) -> Bool {
        let value = filter[serializedKey]
        return (value as? NSNumber)?.boolValue ?? (value as? NSString)?.boolValue ?? false
    }
}
