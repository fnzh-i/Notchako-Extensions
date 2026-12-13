import XCTest
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime

final class RuntimeConstantsTests: XCTestCase {
    func testLimitsAreSane() {
        XCTAssertGreaterThan(ExtensionRuntime.launchTimeout, ExtensionRuntime.handshakeTimeout)
        XCTAssertGreaterThan(ExtensionRuntime.outgoingQueueLimit, 0)
        XCTAssertGreaterThan(ExtensionRuntime.violationLimit, 0)
    }
}
