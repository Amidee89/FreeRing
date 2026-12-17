import XCTest
import FreeRingProtocol
import FreeRingCore

final class SmokeTests: XCTestCase {
    func testModuleVersions() {
        XCTAssertEqual(FreeRingProtocolInfo.version, "1.0.0")
        XCTAssertEqual(FreeRingCoreInfo.version, "1.0.0")
    }
}
