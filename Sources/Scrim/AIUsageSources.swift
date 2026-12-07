import Darwin
import Foundation
import Security
import ScrimCore

enum AIUsageSourceError: LocalizedError {
    case claudeCLI, claudeSetup, loginFailed, missingKey, invalidResponse, http(Int), cliMissing, cliTimeout, codexLogin, empty, file
    var errorDescription: String? {
        switch self {
        case .claudeCLI: return "Claude Code CLI が見つかりません。インストールしてから接続してください。"
        case .claudeSetup: return "Claude Codeの接続ファイルを準備できませんでした。"
        case .loginFailed: return "ChatGPTのログインが完了しませんでした。もう一度お試しください。"
        case .missingKey: return "管理キーを登録してください。"
        case .invalidResponse: return "利用状況の応答形式が想定と異なります。"
        case .http(let status): return "利用状況を取得できません（HTTP \(status)）。キーと権限を確認してください。"
        case .cliMissing: return "Codex CLI が見つかりません。"
        case .cliTimeout: return "Codex CLI の応答がタイムアウトしました。"
        case .codexLogin: return "選んだプロファイルで Codex CLI に ChatGPT アカウントでログインしてください。"
        case .empty: return "取得元から表示できる利用枠がまだ返っていません。"
        case .file: return "Claude Codeのログイン後、接続したセッションで最初の応答を受け取ると表示されます。"
        }
    }
}

enum AIUsageKeys {
    static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Scrim.AIUsage",
         kSecAttrAccount as String: id.uuidString]
    }
    static func read(_ id: UUID) -> String? {
        var request = query(id)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ key: String, id: UUID) -> Bool {
        let request = query(id)
        let data = [kSecValueData as String: Data(key.utf8)]
        let result = SecItemUpdate(request as CFDictionary, data as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(request.merging(data) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
    static func delete(_ id: UUID) -> Bool {
        let status = SecItemDelete(query(id) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

enum AIUsageCodex {
    struct Reading: Sendable {
        let metrics: [AIUsageMetric]
        let account: String?
    }
    static func read(home: String, executable: String? = nil) async throws -> Reading {
        let worker = Task.detached(priority: .utility) { try fetch(home: home, executable: executable) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    static func login(home: String, executable: String? = nil, open: @escaping @Sendable (URL) -> Void) async throws {
        let worker = Task.detached(priority: .utility) { _ = try fetch(home: home, executable: executable, openLogin: open) }
        try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private static func fetch(home: String, executable override: String?, openLogin: (@Sendable (URL) -> Void)? = nil) throws -> Reading {
        let fm = FileManager.default
        let userHome = fm.homeDirectoryForCurrentUser.path
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let dirs = ["\(userHome)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] +
            path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        guard let executable = override ?? dirs.map({ "\($0)/codex" }).first(where: fm.isExecutableFile(atPath:)) else {
            throw AIUsageSourceError.cliMissing
        }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = fm.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["CODEX_HOME"] = (home.isEmpty ? "\(userHome)/.codex" : (home as NSString).expandingTildeInPath)
        environment["PATH"] = dirs.joined(separator: ":")
        for name in ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "CODEX_SQLITE_HOME"] {
            environment.removeValue(forKey: name)
        }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning { process.terminate() }
        }
        var deadline = ProcessInfo.processInfo.systemUptime + 15
        var buffer = Data()
        func send(_ message: String) throws {
            try writer.write(contentsOf: Data((message + "\n").utf8))
        }
        func receive(where matches: ([String: Any]) -> Bool) throws -> [String: Any] {
            while ProcessInfo.processInfo.systemUptime < deadline {
                try Task.checkCancellation()
                if let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard let value = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          matches(value) else { continue }
                    return value
                }
                var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let timeout = Int32(min(250, max(1, (deadline - ProcessInfo.processInfo.systemUptime) * 1000)))
                let ready = poll(&descriptor, 1, timeout)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw AIUsageSourceError.invalidResponse
                }
                var chunk = [UInt8](repeating: 0, count: 8192)
                let size = Darwin.read(reader.fileDescriptor, &chunk, chunk.count)
                guard size > 0, buffer.count + size <= 1_048_576 else { throw AIUsageSourceError.invalidResponse }
                buffer.append(contentsOf: chunk.prefix(size))
            }
            throw AIUsageSourceError.cliTimeout
        }
        func result(_ id: Int) throws -> [String: Any] {
            let message = try receive { $0["id"] as? Int == id }
            guard let value = message["result"] as? [String: Any] else { throw AIUsageSourceError.invalidResponse }
            return value
        }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"scrim","version":"1.0"}}}"#)
        _ = try result(1)
        try send(#"{"method":"initialized","params":{}}"#)
        if let openLogin {
            try send(#"{"id":4,"method":"account/login/start","params":{"type":"chatgpt","useHostedLoginSuccessPage":true,"appBrand":"chatgpt"}}"#)
            let login = try result(4)
            guard login["type"] as? String == "chatgpt",
                  let id = login["loginId"] as? String,
                  let address = login["authUrl"] as? String, let url = URL(string: address),
                  url.scheme == "https", url.host == "auth.openai.com", url.user == nil, url.password == nil else {
                throw AIUsageSourceError.invalidResponse
            }
            try Task.checkCancellation()
            openLogin(url)
            deadline = ProcessInfo.processInfo.systemUptime + 300
            let notice = try receive {
                $0["method"] as? String == "account/login/completed" &&
                ($0["params"] as? [String: Any])?["loginId"] as? String == id
            }
            guard (notice["params"] as? [String: Any])?["success"] as? Bool == true else {
                throw AIUsageSourceError.loginFailed
            }
            // The caller saves the profile and refreshes separately. A usage error must not undo login.
            return Reading(metrics: [], account: nil)
        }
        try send(#"{"id":2,"method":"account/read","params":{"refreshToken":false}}"#)
        let account = try result(2)["account"] as? [String: Any]
        guard account?["type"] as? String == "chatgpt" else { throw AIUsageSourceError.codexLogin }
        try send(#"{"id":3,"method":"account/rateLimits/read"}"#)
        let metrics = try AIUsagePayload.codex(JSONSerialization.data(withJSONObject: result(3)))
        let identity = ["email", "planType"].compactMap { account?[$0] as? String }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Reading(metrics: metrics, account: identity.isEmpty ? nil : identity)
    }
}

enum AIUsageClaudeConnection {
    struct Files { let launcher: URL; let output: URL }

    static func prepare(id: UUID, root: URL? = nil, executable: String? = nil, helper: URL? = nil) throws -> Files {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let paths = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        guard let cli = executable ?? paths.map({ "\($0)/claude" }).first(where: fm.isExecutableFile(atPath:)) else {
            throw AIUsageSourceError.claudeCLI
        }
        guard let hook = helper ?? Bundle.main.url(forResource: "claude-usage-statusline", withExtension: "sh") else {
            throw AIUsageSourceError.claudeSetup
        }
        let directory = (root ?? home.appending(path: "Library/Application Support/Scrim/Claude Accounts"))
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let config = directory.appendingPathComponent("config", isDirectory: true)
        let output = directory.appendingPathComponent("usage.json")
        let settings = directory.appendingPathComponent("statusline.json")
        let launcher = directory.appendingPathComponent("Connect Claude.command")
        try fm.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let command = "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin /bin/sh \(quote(hook.path)) \(quote(output.path))"
        let settingsJSON = try JSONSerialization.data(withJSONObject: [
            "statusLine": ["type": "command", "command": command]
        ])
        try settingsJSON.write(to: settings, options: .atomic)
        let text = """
        #!/bin/sh
        umask 077
        cd \(quote(directory.path)) || exit 1
        export CLAUDE_CONFIG_DIR=\(quote(config.path))
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY
        if ! \(quote(cli)) auth status >/dev/null 2>&1; then
            \(quote(cli)) auth login --claudeai || exit $?
        fi
        exec \(quote(cli)) --settings \(quote(settings.path))

        """
        try text.write(to: launcher, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        return Files(launcher: launcher, output: output)
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private final class AIUsageNoRedirect: NSObject, URLSessionTaskDelegate {
    static let shared = AIUsageNoRedirect()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AIUsageBilling {
    struct Page: Decodable {
        let data: [Bucket]
        let has_more: Bool
        let next_page: String?
    }
    struct Bucket: Decodable {
        struct Row: Decodable {
            struct Amount: Decodable { let value: Double; let currency: String }
            let amount: Amount
        }
        let results: [Row]
    }
    struct OpenAICap: Decodable {
        let threshold_amount: Double
        let currency: String
        let interval: String
        var dollars: Double? {
            guard currency.uppercased() == "USD", interval == "month", threshold_amount >= 0 else { return nil }
            return threshold_amount / 100
        }
    }
    struct ClaudeLimits: Decodable {
        struct Limit: Decodable {
            struct Scope: Decodable { let type: String; let workspace_id: String? }
            let scope: Scope
            let is_enabled: Bool
            let period: String
            let currency: String
            let amount: String?
        }
        let data: [Limit]
        let next_page: String?
    }
    struct ClaudePage: Decodable {
        struct Row: Decodable {
            struct Cost: Decodable { let amount: String; let currency: String }
            let cost: Cost
        }
        let data: [Row]
        let has_more: Bool
        let next_page: String?
    }
    struct GrokUsage: Decodable {
        struct Series: Decodable {
            struct Point: Decodable { let values: [Double] }
            let dataPoints: [Point]?
        }
        let timeSeries: [Series]?
        let limitReached: Bool?
    }
    struct GrokPreview: Decodable { let effectiveSpendingLimit: String? }
    struct GrokBalance: Decodable {
        struct Cents: Decodable { let val: String }
        let total: Cents
    }
    static let live = AIUsageBilling(session: URLSession(configuration: .ephemeral, delegate: AIUsageNoRedirect.shared, delegateQueue: nil))
    let session: URLSession

    private func load<T: Decodable>(_ type: T.Type, url: URL, query: [URLQueryItem] = [],
                                            headers: [String: String], body: Data? = nil) async throws -> T {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AIUsageSourceError.invalidResponse }
        guard (200..<300).contains(status) else { throw AIUsageSourceError.http(status) }
        return try JSONDecoder().decode(type, from: data)
    }

    private func pages(_ next: (String?) async throws -> (Double, Bool, String?)) async throws -> Double {
        var total = 0.0
        var cursor: String?
        var visited = Set<String>()
        for _ in 0..<100 {
            try Task.checkCancellation()
            let (value, more, token) = try await next(cursor)
            total += value
            guard more else { return total }
            guard let token, !token.isEmpty, visited.insert(token).inserted else { break }
            cursor = token
        }
        throw AIUsageSourceError.invalidResponse
    }

    func openAI(key: String, project: String, budget: Double?, now: Date) async throws -> [AIUsageMetric] {
        let month = AIUsagePayload.utcMonth(containing: now)
        let root = URL(string: "https://api.openai.com/v1/organization")!
        let url = root.appendingPathComponent("costs")
        let headers = ["Authorization": "Bearer \(key)"]
        if !project.isEmpty, !validIdentifier(project) { throw AIUsageSourceError.invalidResponse }
        let organizationCap = root.appendingPathComponent("spend_limit")
        let projectCap = root.appendingPathComponent("projects").appendingPathComponent(project).appendingPathComponent("spend_limit")
        async let cap = try? load(OpenAICap.self, url: project.isEmpty ? organizationCap : projectCap, headers: headers)
        var query = [URLQueryItem(name: "start_time", value: String(Int(month.start.timeIntervalSince1970))),
                     URLQueryItem(name: "limit", value: "31")]
        if !project.isEmpty { query.append(.init(name: "project_ids[]", value: project)) }
        let amount = try await pages { cursor in
            let page = try await load(Page.self, url: url, query: query + pageQuery(cursor),
                                      headers: headers)
            let values = page.data.flatMap(\.results).map(\.amount)
            guard values.allSatisfy({ $0.currency.lowercased() == "usd" }) else { throw AIUsageSourceError.invalidResponse }
            return (values.reduce(0) { $0 + $1.value }, page.has_more, page.next_page)
        }
        let limit = (await cap)?.dollars
        return monthlyRows(amount, cap: limit, budget: budget, month: month)
    }

    func claude(key: String, workspace: String, budget: Double?, now: Date) async throws -> [AIUsageMetric] {
        let month = AIUsagePayload.utcMonth(containing: now)
        let url = URL(string: "https://api.anthropic.com/v1/organizations/analytics/cost")!
        let iso = ISO8601DateFormatter()
        var query = [URLQueryItem(name: "starting_at", value: iso.string(from: month.start)),
                     URLQueryItem(name: "limit", value: "1000")]
        if !workspace.isEmpty { query.append(.init(name: "workspace_ids[]", value: workspace)) }
        async let limit = try? claudeLimit(key: key, workspace: workspace)
        let amount = try await pages { cursor in
            let page = try await load(ClaudePage.self, url: url, query: query + pageQuery(cursor),
                                      headers: ["x-api-key": key, "anthropic-version": "2026-10-21",
                                                "anthropic-beta": "analytics-usage-cost-2026-08-24"])
            let values = try page.data.map { row -> Double in
                guard row.cost.currency.lowercased() == "usd", let cents = Double(row.cost.amount), cents.isFinite else {
                    throw AIUsageSourceError.invalidResponse
                }
                return cents / 100
            }
            return (values.reduce(0, +), page.has_more, page.next_page)
        }
        return monthlyRows(amount, cap: await limit, budget: budget, month: month)
    }

    private func claudeLimit(key: String, workspace: String) async throws -> Double? {
        let url = URL(string: "https://api.anthropic.com/v1/organizations/spend_limits")!
        let headers = ["x-api-key": key, "anthropic-version": "2026-10-21",
                       "anthropic-beta": "spend-limit-reads-2026-09-26"]
        let scopes = workspace.isEmpty ? ["organization", "usage_tier"] : ["workspace"]
        // Do not compare organization caps to spending filtered to one workspace.
        var query = [URLQueryItem(name: "limit", value: "100")]
        if !workspace.isEmpty { query.append(.init(name: "workspace_id", value: workspace)) }
        var minimum: Double?
        var cursor: String?
        var visited = Set<String>()
        for _ in 0..<20 {
            let page = try await load(ClaudeLimits.self, url: url, query: query + pageQuery(cursor), headers: headers)
            for row in page.data where row.is_enabled && row.period == "monthly" && row.currency.uppercased() == "USD" {
                guard scopes.contains(row.scope.type), workspace.isEmpty || row.scope.workspace_id == workspace,
                      let amount = row.amount, let cents = Double(amount), cents.isFinite, cents >= 0 else { continue }
                minimum = min(minimum ?? cents, cents)
            }
            guard let next = page.next_page else { return minimum.map { $0 / 100 } }
            guard !next.isEmpty, visited.insert(next).inserted else { break }
            cursor = next
        }
        throw AIUsageSourceError.invalidResponse
    }

    func grok(key: String, team: String, budget: Double?, now: Date) async throws -> [AIUsageMetric] {
        guard validIdentifier(team) else { throw AIUsageSourceError.invalidResponse }
        let month = AIUsagePayload.utcMonth(containing: now)
        let root = URL(string: "https://management-api.x.ai/v1/billing/teams")!.appendingPathComponent(team)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let body = try JSONSerialization.data(withJSONObject: ["analyticsRequest": [
            "timeRange": ["startTime": format.string(from: month.start),
                          "endTime": format.string(from: now.addingTimeInterval(1)), "timezone": "Etc/GMT"],
            "timeUnit": "TIME_UNIT_DAY",
            "values": [["name": "usd", "aggregation": "AGGREGATION_SUM"]], "groupBy": [], "filters": []
        ]])
        let headers = ["Authorization": "Bearer \(key)"]
        async let preview = try? load(GrokPreview.self, url: root.appending(path: "postpaid/invoice/preview"), headers: headers)
        async let balance = try? load(GrokBalance.self, url: root.appending(path: "prepaid/balance"), headers: headers)
        let usage = try await load(GrokUsage.self, url: root.appending(path: "usage"), headers: headers, body: body)
        guard usage.limitReached != true else { throw AIUsageSourceError.invalidResponse }
        let series = usage.timeSeries ?? []
        let amounts = try series.flatMap { $0.dataPoints ?? [] }.map { point -> Double in
            guard let value = point.values.first else { throw AIUsageSourceError.invalidResponse }
            return value
        }
        var rows = [monthly(amounts.reduce(0, +), budget: budget, month: month)]
        if let cents = (await preview)?.effectiveSpendingLimit.flatMap(Double.init), cents.isFinite, cents >= 0 {
            rows.append(.init(id: "postpaidCap", title: "後払い上限（実効）", used: cents / 100, unit: .usd))
        }
        if let value = (await balance)?.total.val, let cents = Double(value), cents.isFinite {
            // The billing ledger represents available credit as a negative charge.
            rows.append(.init(id: "prepaid", title: "前払いクレジット残高", used: -cents / 100, unit: .usd))
        }
        return rows
    }

    private func validIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { $0 == 45 || $0 == 95 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }
    private func monthlyRows(_ amount: Double, cap: Double?, budget: Double?, month: DateInterval) -> [AIUsageMetric] {
        guard let cap else { return [monthly(amount, budget: budget, month: month)] }
        var rows = [AIUsageMetric(id: "month", title: "今月のAPI支出 / 公式上限", used: amount, limit: cap, unit: .usd, resetsAt: month.end)]
        if let budget {
            rows.append(.init(id: "budget", title: "登録予算との比較", used: amount, limit: budget, unit: .usd))
        }
        return rows
    }
    private func pageQuery(_ cursor: String?) -> [URLQueryItem] {
        cursor.map { [URLQueryItem(name: "page", value: $0)] } ?? []
    }
    private func monthly(_ amount: Double, budget: Double?, month: DateInterval) -> AIUsageMetric {
        .init(id: "month", title: budget == nil ? "今月のAPI支出" : "今月のAPI支出 / 登録予算",
              used: amount, limit: budget, unit: .usd, resetsAt: month.end)
    }
}
