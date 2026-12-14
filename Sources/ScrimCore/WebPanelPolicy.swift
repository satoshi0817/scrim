import Foundation

public enum WebPanelPolicy {
    public static let slackDomain = "slack.com"

    public static func isSlackWeb(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == slackDomain || host.hasSuffix("." + slackDomain)
    }

    public static func allowsAutomaticRecovery(from launchURL: URL, to pageURL: URL) -> Bool {
        guard isRecoverableAddress(launchURL), isRecoverableAddress(pageURL) else { return false }
        if isSlackWeb(launchURL), isSlackWeb(pageURL) { return true }
        return launchURL.scheme?.lowercased() == pageURL.scheme?.lowercased()
            && launchURL.host?.lowercased() == pageURL.host?.lowercased()
            && effectivePort(launchURL) == effectivePort(pageURL)
    }

    private static func effectivePort(_ url: URL) -> Int {
        url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    }

    private static let authenticationRoutes = [
        "auth", "authenticate", "authorization", "authorize", "callback", "login", "log-in", "logout", "log-out",
        "oauth", "oauth2", "openid", "saml", "signin", "sign-in", "signout", "sign-out", "sso", "workspace-signin"
    ]
    private static let authenticationParameters = [
        "access_token", "auth", "client_id", "code", "code_challenge", "id_token", "oauth_token", "redirect_uri",
        "refresh_token", "response_type", "samlrequest", "samlresponse", "state", "ticket", "token"
    ]

    private static func isRecoverableAddress(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil else { return false }
        let labels = host.split(separator: ".").dropLast(2)
        let routes = (parts.path + "/" + (parts.fragment ?? "")).lowercased().split(whereSeparator: { "/?#".contains($0) })
        return !labels.contains(where: { authenticationRoutes.contains(String($0)) })
            && !routes.contains(where: { authenticationRoutes.contains(String($0)) })
            && !(parts.fragment?.contains("=") ?? false)
            && !(parts.queryItems?.contains(where: { authenticationParameters.contains($0.name.lowercased()) }) ?? false)
    }

    /// Standard Notion "Copy link to view" URLs identify the selected view with v.
    public static func notionViewURL(_ input: String) -> URL? {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), ["https", "notion"].contains(scheme),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil,
              ["notion.so", "notion.site", "notion.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              host != "calendar.notion.com", !parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty,
              let view = parts.queryItems?.first(where: { $0.name == "v" })?.value,
              view.range(of: #"^(?:[0-9a-fA-F]{32}|[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})$"#, options: .regularExpression) != nil else { return nil }
        parts.scheme = "https"
        parts.queryItems = [URLQueryItem(name: "v", value: view)]
        return parts.url
    }
    public static func isNotionCalendar(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "calendar.notion.com"
    }
    public static func canReturnToToday(_ url: URL) -> Bool {
        isNotionCalendar(url) && !url.path.hasPrefix("/auth") && !url.path.hasPrefix("/login")
    }
    /// Login callbacks and dated routes are transient, not panel launch addresses.
    public static func launchURL(_ url: URL) -> URL {
        isNotionCalendar(url) ? URL(string: "https://calendar.notion.com/")! : url
    }
    public static func savedURL(_ navigated: URL, previous: URL) -> URL {
        if notionViewURL(previous.absoluteString) != nil { return previous }
        if isNotionCalendar(previous) { return launchURL(previous) }
        // Slack may detour through sign-in before returning to the workspace or channel.
        if isSlackWeb(previous) { return previous }
        let parts = URLComponents(url: navigated, resolvingAgainstBaseURL: false)
        let transient = ["code", "access_token", "id_token", "refresh_token"]
        if parts?.queryItems?.contains(where: { transient.contains($0.name.lowercased()) }) == true { return launchURL(previous) }
        return launchURL(navigated)
    }
}


public extension SettingsStore {
    func normalizeWebLaunchURLs() {
        func normalized(_ records: [PanelRecord]) -> [PanelRecord]? {
            guard records.contains(where: { WebPanelPolicy.launchURL($0.url) != $0.url }) else { return nil }
            return records.map { record in
                var record = record
                record.url = WebPanelPolicy.launchURL(record.url)
                return record
            }
        }
        if let local = normalized(panels) { panels = local }
        if let shared = normalized(sharedPagePanels) { sharedPagePanels = shared }
        var layouts = layoutsByDisplay
        var changed = false
        for key in Array(layouts.keys) {
            guard var layout = layouts[key] else { continue }
            for index in layout.panels.indices {
                let clean = WebPanelPolicy.launchURL(layout.panels[index].url)
                if clean != layout.panels[index].url { layout.panels[index].url = clean; changed = true }
            }
            layouts[key] = layout
        }
        if changed { layoutsByDisplay = layouts }
    }
}
