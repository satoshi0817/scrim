import XCTest
@testable import ScrimCore

final class WebPanelPolicyTests: XCTestCase {
    func testCalendarAuthAndDatedRoutesNeverBecomeLaunchURLs() {
        let root = URL(string: "https://calendar.notion.com/")!
        for path in ["auth?code=synthetic", "week/2020/1/1", "?date=2020-01-01"] {
            let url = URL(string: "https://calendar.notion.com/" + path)!
            XCTAssertEqual(WebPanelPolicy.launchURL(url), root)
            XCTAssertEqual(WebPanelPolicy.savedURL(url, previous: root), root)
        }
        XCTAssertFalse(WebPanelPolicy.canReturnToToday(URL(string: "https://calendar.notion.com/auth")!))
        XCTAssertTrue(WebPanelPolicy.canReturnToToday(root))
    }
    func testOtherWebPanelsKeepTheirNavigation() {
        let url = URL(string: "https://example.invalid/report?date=2020-01-01")!
        XCTAssertEqual(WebPanelPolicy.launchURL(url), url)
        XCTAssertEqual(WebPanelPolicy.savedURL(url, previous: URL(string: "https://example.invalid/")!), url)
    }
    func testSlackCompatibilityIsLimitedToHTTPSOnSlackDomains() {
        for address in ["https://slack.com/signin", "https://app.slack.com/client/T123/C456",
                        "https://team.SLACK.com:443/archives/C456"] {
            XCTAssertTrue(WebPanelPolicy.isSlackWeb(URL(string: address)!), address)
        }
        for address in ["http://app.slack.com", "https://app.slack.com:8443", "https://app.slack.com@other.invalid",
                        "https://user@app.slack.com", "https://app.slack.com.other.invalid", "https://notslack.com",
                        "https://slack-redir.net", "file:///slack.com"] {
            XCTAssertFalse(WebPanelPolicy.isSlackWeb(URL(string: address)!), address)
        }
    }
    func testSlackSignInDetoursKeepTheConfiguredWorkspaceLink() {
        let channel = URL(string: "https://app.slack.com/client/T123/C456?thread_ts=123.456")!
        for address in ["https://app.slack.com/workspace-signin", "https://slack.com/signin?code=synthetic",
                        "https://idp.example.invalid/login", "https://app.slack.com/client/T123/C789"] {
            XCTAssertEqual(WebPanelPolicy.savedURL(URL(string: address)!, previous: channel), channel)
        }
    }
    func testPeekPreferenceCanRestoreClickThroughBehavior() {
        XCTAssertFalse(VisibilityPlan(state: .peek).ignoresMouseEvents)
        XCTAssertTrue(VisibilityPlan(state: .peek, peekAllowsInteraction: false).ignoresMouseEvents)
        XCTAssertTrue(VisibilityPlan(state: .hidden).ignoresMouseEvents)
    }
}
