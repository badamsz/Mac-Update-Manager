import XCTest
@testable import UpdateKit

final class AppLocationTests: XCTestCase {
    func testWhereTheAppRuns() {
        let home = "/Users/me"
        XCTAssertEqual(AppLocation(bundlePath: "/Applications/Mac Update Manager.app", home: home), .applications)
        XCTAssertEqual(AppLocation(bundlePath: "/Users/me/Applications/Mac Update Manager.app", home: home), .applications)
        XCTAssertEqual(AppLocation(bundlePath: "/Users/me/Downloads/MacUpdateManager-0.1.3-127a27c/Mac Update Manager.app", home: home), .elsewhere)
        XCTAssertEqual(AppLocation(bundlePath: "/private/var/folders/x/T/AppTranslocation/ABC/d/Mac Update Manager.app", home: home), .readOnly)
        XCTAssertEqual(AppLocation(bundlePath: "/Volumes/Mac Update Manager/Mac Update Manager.app", home: home), .readOnly)
    }

    func testSelfUpdateOnlyNeedsAWritableCopy() {
        XCTAssertNil(AppLocation.applications.selfUpdateProblem)
        XCTAssertNil(AppLocation.elsewhere.selfUpdateProblem)
        XCTAssertNotNil(AppLocation.readOnly.selfUpdateProblem)
    }

    func testLoginItemAdvice() {
        // The screenshot: in Applications, "Operation not permitted".
        let denied = AppLocation.loginItemAdvice(errorDescription: "The operation couldn’t be completed. Operation not permitted",
                                                 errorCode: 1, location: .applications)
        XCTAssertTrue(denied.contains("Login Items & Extensions"))
        // From a Downloads build: the location is the fix.
        let downloads = AppLocation.loginItemAdvice(errorDescription: "Operation not permitted", errorCode: 1, location: .elsewhere)
        XCTAssertTrue(downloads.contains("Applications folder"))
        // Anything else: macOS's own words.
        XCTAssertEqual(AppLocation.loginItemAdvice(errorDescription: "Something else", errorCode: 22, location: .applications), "Something else")
    }
}
