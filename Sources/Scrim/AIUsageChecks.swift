import Foundation
import ScrimCore

private struct AIUsageCheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ description: String) throws {
    if !condition() { throw AIUsageCheckFailure(description: description) }
}

/// Intercepts every request in the fixture session. No API calls or Keychain access.
private final class AIUsageFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = components.queryItems ?? []
        func parameter(_ key: String) -> String? { query.first { $0.name == key }?.value }
        let status: Int
        let body: String
        switch (url.host ?? "", url.path) {
        case ("api.openai.com", "/v1/organization/costs")
            where parameter("project_ids[]") == "proj_fixture" && parameter("start_time") == "1796083200"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-openai":
            status = 200
            body = parameter("page") == nil
                ? #"{"data":[{"results":[{"amount":{"value":8.25,"currency":"usd"}}]}],"has_more":true,"next_page":"next"}"#
                : #"{"data":[{"results":[{"amount":{"value":1.75,"currency":"usd"}}]}],"has_more":false,"next_page":null}"#
        case ("api.openai.com", "/v1/organization/projects/proj_fixture/spend_limit"):
            status = 200
            body = #"{"threshold_amount":2500,"currency":"USD","interval":"month"}"#
        case ("api.anthropic.com", "/v1/organizations/analytics/cost")
            where ["wrkspc_fixture", "wrkspc_capped"].contains(parameter("workspace_ids[]") ?? "")
            && request.value(forHTTPHeaderField: "anthropic-beta") == "analytics-usage-cost-2026-08-24"
            && request.value(forHTTPHeaderField: "x-api-key") == "fixture-claude":
            status = 200
            body = #"{"data":[{"cost":{"amount":"430.500","currency":"USD"}}],"has_more":false,"next_page":null}"#
        case ("api.anthropic.com", "/v1/organizations/spend_limits")
            where parameter("workspace_id") == "wrkspc_capped":
            status = 200
            body = #"{"data":[{"scope":{"type":"workspace","workspace_id":"wrkspc_capped"},"period":"monthly","is_enabled":true,"currency":"USD","amount":"5000"},{"scope":{"type":"usage_tier"},"period":"monthly","is_enabled":true,"currency":"USD","amount":"1000"}],"next_page":null}"#
        case ("api.anthropic.com", "/v1/organizations/spend_limits")
            where parameter("workspace_id") == "wrkspc_fixture":
            status = 403
            body = #"{"error":{"type":"permission_error"}}"#
        case ("management-api.x.ai", "/v1/billing/teams/team_fixture/usage")
            where request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-grok":
            status = 200
            body = #"{"timeSeries":[{"dataPoints":[{"values":[3.75]},{"values":[2.25]}]}],"limitReached":false}"#
        case ("management-api.x.ai", "/v1/billing/teams/team_fixture/postpaid/invoice/preview"):
            status = 200
            body = #"{"effectiveSpendingLimit":"20000"}"#
        case ("management-api.x.ai", "/v1/billing/teams/team_fixture/prepaid/balance"):
            status = 200
            body = #"{"total":{"val":"-4000"}}"#
        default:
            status = 400
            body = #"{"error":"Unexpected fixture request"}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

func verifyAIUsage() async throws {
    let kind = WidgetSpec(kind: .aiUsage)
    try expect(WidgetSpec(url: kind.url) == kind, "AI usage widget URL must round-trip")
    let now = ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z")!
    let month = AIUsagePayload.utcMonth(containing: now)
    try expect(month.end.timeIntervalSince(month.start) == 31 * 86_400, "Calendar month uses UTC and handles December")

    let claudeData = Data(#"{"rate_limits":{"five_hour":{"used_percentage":25,"resets_at":1796083200},"spend_limit":{"used_usd":2,"limit_usd":10}}}"#.utf8)
    let parsedClaude = try AIUsagePayload.claudeStatus(claudeData)
    try expect(parsedClaude.map(\.fraction) == [0.25, 0.2], "Claude usage and gateway spend must stay separate")
    let emptyClaude = try AIUsagePayload.claudeStatus(Data(#"{"cost":{"total_cost_usd":3}}"#.utf8))
    try expect(emptyClaude.isEmpty, "Claude session cost is not an account quota")

    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let cli = temporary.appendingPathComponent("codex-fixture")
    let cliText = #"""
    #!/bin/sh
    set -eu
    IFS= read -r init
    case "$init" in *initialize*) ;; *) exit 10 ;; esac
    echo '{"id":1,"result":{}}'
    IFS= read -r initialized
    case "$initialized" in *initialized*) ;; *) exit 11 ;; esac
    IFS= read -r account
    case "$account" in *account/read*) ;; *) exit 12 ;; esac
    printf '{"id":2,"result":{"account":{"type":"chatgpt","email":"%s@example.invalid","planType":"plus"}}}\n' "${CODEX_HOME##*/}"
    IFS= read -r usage
    case "$usage" in *account/rateLimits/read*) ;; *) exit 13 ;; esac
    echo '{"id":3,"result":{"rateLimits":{"primary":{"usedPercent":22,"windowDurationMins":300,"resetsAt":1796083200}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":45,"windowDurationMins":300,"resetsAt":1796083200},"secondary":{"usedPercent":90,"windowDurationMins":10080}}}}}'
    """#
    try cliText.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    async let personal = AIUsageCodex.read(home: temporary.appendingPathComponent("personal").path, executable: cli.path)
    async let work = AIUsageCodex.read(home: temporary.appendingPathComponent("work").path, executable: cli.path)
    let (one, two) = try await (personal, work)
    try expect(one.account?.hasPrefix("personal@") == true && two.account?.hasPrefix("work@") == true,
               "Two Codex accounts need independently selected homes")
    try expect(one.metrics.map(\.used) == [45, 90] && one.metrics.first?.resetsAt == month.start,
               "Codex should prefer scoped buckets and convert epoch reset times")

    let loginCLI = temporary.appendingPathComponent("login-fixture")
    let loginText = #"""
    #!/bin/sh
    set -eu
    read -r initialize
    echo '{"id":1,"result":{}}'
    read -r initialized
    read -r request
    case "$request" in *account/login/start*) ;; *) exit 10 ;; esac
    echo '{"id":4,"result":{"type":"chatgpt","loginId":"fixture","authUrl":"https://auth.openai.com/authorize"}}'
    echo '{"method":"account/login/completed","params":{"loginId":"other","success":false}}'
    echo '{"method":"account/login/completed","params":{"loginId":"fixture","success":true}}'
    """#
    try loginText.write(to: loginCLI, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: loginCLI.path)
    let (links, continuation) = AsyncStream<URL>.makeStream()
    try await AIUsageCodex.login(home: temporary.path, executable: loginCLI.path) { continuation.yield($0) }
    continuation.finish()
    var iterator = links.makeAsyncIterator()
    let link = await iterator.next()
    try expect(link?.host == "auth.openai.com", "Login must open the official browser URL and match the login notification")

    let claudeFixture = temporary.appendingPathComponent("Claude's CLI")
    let fixtureText = #"""
    #!/bin/sh
    set -eu
    test -d "$CLAUDE_CONFIG_DIR"
    case "$*" in
      "auth status") test -f "$CLAUDE_CONFIG_DIR/mock-login" ;;
      "auth login --claudeai") touch "$CLAUDE_CONFIG_DIR/mock-login" ;;
      --settings*)
        command=$(/usr/bin/jq -r '.statusLine.command' "$2")
        printf '%s\n' '{"rate_limits":{"seven_day":{"used_percentage":25}}}' | /bin/sh -c "$command" ;;
      *) exit 2 ;;
    esac
    """#
    try fixtureText.write(to: claudeFixture, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claudeFixture.path)
    if let helper = Bundle.main.url(forResource: "claude-usage-statusline", withExtension: "sh") {
        let connection = try AIUsageClaudeConnection.prepare(id: UUID(), root: temporary.appendingPathComponent("Claude's accounts"),
                                                             executable: claudeFixture.path, helper: helper)
        let launcher = Process()
        launcher.executableURL = connection.launcher
        launcher.standardOutput = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
        try expect(launcher.terminationStatus == 0, "Claude launcher must call official login and pass separate settings")
        let usage = try AIUsagePayload.claudeStatus(Data(contentsOf: connection.output))
        try expect(usage.first?.used == 25, "Claude status line must reach the correct account file")
    }

    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [AIUsageFixtureProtocol.self]
    let billing = AIUsageBilling(session: URLSession(configuration: config))
    let openAI = try await billing.openAI(key: "fixture-openai", project: "proj_fixture", budget: 20, now: now)
    try expect(openAI.map(\.used) == [10, 10] && openAI.map(\.limit) == [25, 20],
               "OpenAI must sum both pages and distinguish the official cap from the tracking budget")
    let claude = try await billing.claude(key: "fixture-claude", workspace: "wrkspc_fixture", budget: 30, now: now)
    try expect(claude.first?.used == 4.305 && claude.first?.limit == 30,
               "Claude must convert fractional cents and keep costs visible if cap access is denied")
    let capped = try await billing.claude(key: "fixture-claude", workspace: "wrkspc_capped", budget: nil, now: now)
    try expect(capped.first?.limit == 50, "A workspace must not be compared to a different scope's cap")
    let grok = try await billing.grok(key: "fixture-grok", team: "team_fixture", budget: nil, now: now)
    try expect(grok.map(\.used) == [6, 200, 40] && grok.allSatisfy { $0.fraction == nil },
               "Grok costs, postpaid limit and prepaid credits must not share a progress bar")
    print("AI usage checks passed")
}
