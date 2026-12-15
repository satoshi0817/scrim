import AppKit
import ScrimCore

@MainActor
enum SlackWebNavigation {
    private static let desktopUserAgent: String? = {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari"),
              let version = Bundle(url: safari)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              version.range(of: #"^[0-9]+(?:\.[0-9]+){0,2}$"#, options: .regularExpression) != nil else { return nil }
        // Safari and WKWebView use system WebKit. Use the installed version and identify Scrim.
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15 Scrim"
    }()

    static func userAgent(for url: URL) -> String? {
        WebPanelPolicy.isSlackWeb(url) ? desktopUserAgent : nil
    }

    // Mirror isSlackWeb in the click listener so Slack's router receives its own links.
    static let keepsLinkInPanel = """
        const isSlack = url => url.protocol === 'https:' && !url.port && !url.username && !url.password &&
            (url.hostname === '\(WebPanelPolicy.slackDomain)' || url.hostname.endsWith('.\(WebPanelPolicy.slackDomain)'));
        const target = (link.target || document.querySelector('base[target]')?.target || '').toLowerCase();
        if (window === window.top && ['', '_self', '_parent', '_top'].includes(target) &&
            !event.metaKey && !event.shiftKey && !event.altKey && !event.ctrlKey &&
            isSlack(new URL(location.href)) && isSlack(new URL(link.href))) return;
        """
}
