import XCTest
@testable import UpdateKit

final class AppVersionTests: XCTestCase {
    private func v(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> AppVersion {
        guard let version = AppVersion(s) else {
            XCTFail("could not parse \(s)", file: file, line: line)
            return AppVersion("0")!
        }
        return version
    }

    func testParsesCommonFormats() {
        XCTAssertEqual(v("1.2.3").components, [1, 2, 3])
        XCTAssertEqual(v("v1.2").components, [1, 2])
        XCTAssertEqual(v("Version 3.0").components, [3, 0])
        XCTAssertEqual(v("jq-1.8").components, [1, 8])
        XCTAssertEqual(v("1.176.1,92241").components, [1, 176, 1])
        XCTAssertEqual(v("6.0.2 (6020)").components, [6, 0, 2])
        XCTAssertEqual(v("2024.10.01").components, [2024, 10, 1])
        XCTAssertEqual(v("1.2.").components, [1, 2])
        XCTAssertNil(AppVersion("latest"))
        XCTAssertNil(AppVersion(""))
    }

    func testTrailingZerosAreEqual() {
        XCTAssertEqual(v("1.2"), v("1.2.0"))
        XCTAssertEqual(v("1.2").hashValue, v("1.2.0.0").hashValue)
        XCTAssertNotEqual(v("1.2"), v("1.2.1"))
    }

    func testNumericOrdering() {
        XCTAssertLessThan(v("1.9"), v("1.10"))
        XCTAssertLessThan(v("1.2.3"), v("1.2.3.1"))
        XCTAssertLessThan(v("161.0"), v("161.0.1"))
        XCTAssertLessThan(v("2.9.9"), v("10.0"))
    }

    func testPrereleases() {
        XCTAssertEqual(v("1.2.0-beta.1").prerelease, .init(stage: .beta, number: 1))
        XCTAssertEqual(v("1.2b3").prerelease, .init(stage: .beta, number: 3))
        XCTAssertEqual(v("2.0 RC 2").prerelease, .init(stage: .releaseCandidate, number: 2))
        XCTAssertEqual(v("3.1-alpha").prerelease, .init(stage: .alpha, number: 0))
        XCTAssertEqual(v("162.0b5").prerelease, .init(stage: .beta, number: 5))
        XCTAssertEqual(v("3.7.10beta2").prerelease, .init(stage: .beta, number: 2))

        XCTAssertLessThan(v("1.2.0-beta.1"), v("1.2.0"))
        XCTAssertLessThan(v("1.2.0-alpha"), v("1.2.0-beta"))
        XCTAssertLessThan(v("1.2.0-beta.2"), v("1.2.0-rc.1"))
        XCTAssertLessThan(v("1.2.0-beta.2"), v("1.2.0-beta.10"))
        XCTAssertLessThan(v("1.1.9"), v("1.2.0-beta.1"))
        XCTAssertLessThan(v("162.0b5"), v("162.0"))
        XCTAssertGreaterThan(v("162.0b5"), v("161.0.1"))
    }

    func testSuffixesThatAreNotPrereleases() {
        XCTAssertNil(v("1.2.3-arm64").prerelease)
        XCTAssertNil(v("1.2.3+abc").prerelease)
        XCTAssertNil(v("1.2.3-1").prerelease)
        XCTAssertNil(v("1.0-build").prerelease)
        XCTAssertNil(v("4.0 Premium").prerelease)
        XCTAssertEqual(v("1.2.3-arm64"), v("1.2.3"))
    }

    func testCompareHelper() {
        XCTAssertEqual(AppVersion.compare("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(AppVersion.compare("1.0", "1.1"), .orderedAscending)
        XCTAssertEqual(AppVersion.compare("2", "1.9"), .orderedDescending)
        XCTAssertNil(AppVersion.compare("latest", "1.0"))
    }
}
