import XCTest

final class SANavigatorControllerProviderTests: XCTestCase {
    func testMainThreadCreatesOnce() {
        let provider = SANavigatorControllerProvider()
        let object = NSObject()
        DispatchQueue.main.syncIfNeeded {
            XCTAssertTrue(provider.controller {
                XCTAssertTrue(Thread.isMainThread)
                return object
            } === object)
            XCTAssertTrue(provider.controller {
                XCTFail("The navigator must only initialize once")
                return NSObject()
            } === object)
        }
    }

    func testWorkerFirstUseInitializesOnMain() {
        let provider = SANavigatorControllerProvider()
        let finished = expectation(description: "worker gets navigator")
        DispatchQueue.global().async {
            _ = provider.controller {
                XCTAssertTrue(Thread.isMainThread)
                return NSObject()
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }

    func testConcurrentWorkersShareOneInstance() {
        let provider = SANavigatorControllerProvider()
        let object = NSObject()
        let finished = expectation(description: "all workers get the same navigator")
        finished.expectedFulfillmentCount = 32
        let initialized = expectation(description: "navigator initializes once")
        initialized.assertForOverFulfill = true
        for _ in 0..<32 {
            DispatchQueue.global().async {
                XCTAssertTrue(provider.controller {
                    XCTAssertTrue(Thread.isMainThread)
                    initialized.fulfill()
                    return object
                } === object)
                finished.fulfill()
            }
        }
        wait(for: [finished, initialized], timeout: 5)
    }

    func testMainCanInitializeWhileWorkerWaitsForMainQueue() {
        let workerReachedHop = DispatchSemaphore(value: 0)
        let provider = SANavigatorControllerProvider(executeOnMain: { initialize in
            workerReachedHop.signal()
            return DispatchQueue.main.sync(execute: initialize)
        })
        let object = NSObject()
        let finished = expectation(description: "waiting worker reuses main's navigator")
        DispatchQueue.main.syncIfNeeded {
            DispatchQueue.global().async {
                XCTAssertTrue(provider.controller {
                    XCTFail("Main should have initialized before the worker's queued block")
                    return NSObject()
                } === object)
                finished.fulfill()
            }
            guard workerReachedHop.wait(timeout: .now() + 5) == .success else {
                XCTFail("Worker never reached the main-queue hop")
                return
            }
            XCTAssertTrue(provider.controller { object } === object)
        }
        wait(for: [finished], timeout: 5)
    }

    func testCachedWorkerAccessDoesNotNeedMainQueue() {
        let provider = SANavigatorControllerProvider(executeOnMain: { _ in
            XCTFail("Cached access must not hop to main")
            return NSObject()
        })
        DispatchQueue.main.syncIfNeeded {
            let object = provider.controller { NSObject() }
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                XCTAssertTrue(provider.controller {
                    XCTFail("Cached access must not initialize")
                    return NSObject()
                } === object)
                finished.signal()
            }
            // Intentionally keep main busy: a new main hop would time out.
            XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        }
    }
}

private extension DispatchQueue {
    func syncIfNeeded(_ work: () -> Void) {
        if Thread.isMainThread { work() } else { sync(execute: work) }
    }
}
