import XCTest
@testable import PureMac

final class SectionNavigationTests: XCTestCase {
    func testBackRetracesDistinctSectionsAndStopsAtOverview() {
        var navigation = SectionNavigation()
        XCTAssertFalse(navigation.canGoBack)
        navigation.select(.protection)
        navigation.select(.protection)
        navigation.select(.performance)
        XCTAssertTrue(navigation.canGoBack)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .protection)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .cleaning(.smartScan))
        XCTAssertFalse(navigation.canGoBack)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .cleaning(.smartScan))
    }

    func testNewDestinationAfterBackRetainsEarlierHistory() {
        var navigation = SectionNavigation()
        navigation.select(.spaceExplorer)
        navigation.select(.duplicates)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .spaceExplorer)
        navigation.select(.cleaning(.userCache))
        navigation.select(.settings)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .cleaning(.userCache))
        navigation.goBack()
        XCTAssertEqual(navigation.current, .spaceExplorer)
        navigation.goBack()
        XCTAssertEqual(navigation.current, .cleaning(.smartScan))
        XCTAssertFalse(navigation.canGoBack)
    }

    func testBackOnlyKeepsTheLastFiftySections() {
        var navigation = SectionNavigation()
        navigation.select(.appleFeatures)
        for _ in 0..<25 {
            navigation.select(.apps)
            navigation.select(.settings)
        }
        for _ in 0..<50 {
            XCTAssertTrue(navigation.canGoBack)
            navigation.goBack()
        }
        XCTAssertEqual(navigation.current, .appleFeatures)
        XCTAssertFalse(navigation.canGoBack)
    }
}
