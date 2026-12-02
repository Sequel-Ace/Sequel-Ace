import Foundation

/// Owns lazy navigator creation without holding a lock while waiting for AppKit's thread.
@objc final class SANavigatorControllerProvider: NSObject {
    @objc static let shared = SANavigatorControllerProvider()

    private let lock = NSLock()
    private var controller: NSObject?
    private let executeOnMain: (@escaping () -> NSObject) -> NSObject

    override convenience init() {
        self.init(executeOnMain: { DispatchQueue.main.sync(execute: $0) })
    }

    /// The injectable hop lets tests pause a worker before main-thread initialization.
    init(executeOnMain: @escaping (@escaping () -> NSObject) -> NSObject) {
        self.executeOnMain = executeOnMain
        super.init()
    }

    @objc(controllerWithInitializer:)
    func controller(initializer: @escaping () -> NSObject) -> NSObject {
        lock.lock()
        let existing = controller
        lock.unlock()
        if let existing = existing { return existing }

        let initialize = {
            // All creators run on main. Recheck because another caller may have
            // initialized the navigator while this worker waited for the queue.
            self.lock.lock()
            defer { self.lock.unlock() }
            if let existing = self.controller { return existing }
            let created = initializer()
            self.controller = created
            return created
        }

        // Never retain the cache lock across a synchronous main-queue hop:
        // session restore can request the navigator on main at the same time.
        return Thread.isMainThread ? initialize() : executeOnMain(initialize)
    }
}
