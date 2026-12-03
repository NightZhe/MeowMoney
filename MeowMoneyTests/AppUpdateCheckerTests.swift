import XCTest
@testable import MeowMoney

final class AppUpdateCheckerTests: XCTestCase {

    func testVersionComparison() {
        XCTAssertTrue(AppUpdateChecker.isVersion("2.0.1", newerThan: "2.0"))
        XCTAssertTrue(AppUpdateChecker.isVersion("2.10", newerThan: "2.9"), "要逐段比數字，不是比字串")
        XCTAssertTrue(AppUpdateChecker.isVersion("3", newerThan: "2.9.9"))
        XCTAssertFalse(AppUpdateChecker.isVersion("2.0", newerThan: "2.0.0"), "缺的段當 0，視為同版")
        XCTAssertFalse(AppUpdateChecker.isVersion("1.0", newerThan: "2.0"), "商店版比較舊（例如 TestFlight 版）不提示")
        XCTAssertFalse(AppUpdateChecker.isVersion("2.0", newerThan: "2.0"))
    }

    func testParsesLookupResponse() {
        let json = #"{"resultCount":1,"results":[{"version":"2.1","minimumOsVersion":"17.0","trackId":6801542476}]}"#
        XCTAssertEqual(
            AppUpdateChecker.parseStoreInfo(from: Data(json.utf8)),
            .init(version: "2.1", minimumOSVersion: "17.0")
        )
    }

    func testParseReturnsNilWhenNotListedOrMalformed() {
        XCTAssertNil(AppUpdateChecker.parseStoreInfo(from: Data(#"{"resultCount":0,"results":[]}"#.utf8)))
        XCTAssertNil(AppUpdateChecker.parseStoreInfo(from: Data("<html>".utf8)))
    }

    func testPromptsWhenNewerAndNeverPrompted() {
        XCTAssertTrue(AppUpdateChecker.shouldPrompt(
            latest: "2.1", current: "2.0", lastPromptedVersion: nil, lastPromptedAt: nil, now: Date()))
    }

    func testDoesNotPromptWhenUpToDate() {
        XCTAssertFalse(AppUpdateChecker.shouldPrompt(
            latest: "2.0", current: "2.0", lastPromptedVersion: nil, lastPromptedAt: nil, now: Date()))
    }

    func testSnoozeSameVersionForADay() {
        let now = Date()
        XCTAssertFalse(AppUpdateChecker.shouldPrompt(
            latest: "2.1", current: "2.0", lastPromptedVersion: "2.1",
            lastPromptedAt: now.addingTimeInterval(-60 * 60), now: now), "一小時前按過稍後，不再跳")
        XCTAssertTrue(AppUpdateChecker.shouldPrompt(
            latest: "2.1", current: "2.0", lastPromptedVersion: "2.1",
            lastPromptedAt: now.addingTimeInterval(-25 * 60 * 60), now: now), "超過一天再提醒一次")
    }

    func testNewerVersionIgnoresPreviousSnooze() {
        let now = Date()
        XCTAssertTrue(AppUpdateChecker.shouldPrompt(
            latest: "2.2", current: "2.0", lastPromptedVersion: "2.1",
            lastPromptedAt: now, now: now), "又出了更新的版本就要馬上提示")
    }

    func testDoesNotPromptWhenDeviceCannotInstallNewVersion() {
        XCTAssertFalse(AppUpdateChecker.shouldPrompt(
            latest: "3.0", current: "2.0", minimumOS: "18.0", deviceOS: "17.5",
            lastPromptedVersion: nil, lastPromptedAt: nil, now: Date()), "裝不了的新版不要叫人去更新")
        XCTAssertTrue(AppUpdateChecker.shouldPrompt(
            latest: "3.0", current: "2.0", minimumOS: "17.0", deviceOS: "17.5",
            lastPromptedVersion: nil, lastPromptedAt: nil, now: Date()))
    }

    func testMarkPromptedStartsSnooze() async {
        let defaults = UserDefaults(suiteName: "AppUpdateCheckerTests-\(UUID())")!
        let now = Date()
        AppUpdateChecker.markPrompted("2.1", defaults: defaults, now: now)
        XCTAssertFalse(AppUpdateChecker.shouldPrompt(
            latest: "2.1", current: "2.0",
            lastPromptedVersion: defaults.string(forKey: "updatePromptLastVersion"),
            lastPromptedAt: defaults.object(forKey: "updatePromptLastDate") as? Date,
            now: now.addingTimeInterval(60)))
    }
}
