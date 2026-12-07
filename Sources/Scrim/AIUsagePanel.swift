import AppKit
import SwiftUI
import ScrimCore

private enum AIUsageProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case chatGPT = "ChatGPT / Codex", claude = "Claude", grok = "Grok"
    var id: Self { self }
    func dashboard(api: Bool) -> URL {
        let link: String
        switch (self, api) {
        case (.chatGPT, false): link = "https://chatgpt.com/codex/settings/usage"
        case (.claude, false): link = "https://claude.ai/settings/usage"
        case (.grok, false): link = "https://grok.com/dashboard/usage"
        case (.chatGPT, true): link = "https://platform.openai.com/usage"
        case (.claude, true): link = "https://platform.claude.com/spending/cost"
        case (.grok, true): link = "https://console.x.ai/"
        }
        return URL(string: link)!
    }
}

private enum AIUsageMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case subscription = "サブスクリプション", api = "API"
    var id: Self { self }
}

private struct AIUsageAccount: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var provider = AIUsageProvider.chatGPT
    var mode = AIUsageMode.subscription
    var automatic = true
    var scope = ""
    var budget: Double?
    var manual: [AIUsageMetric] = []
    var notedAt: Date?

    var canConnect: Bool { mode == .api || provider != .grok }
    var connected: Bool { automatic && canConnect }
    var source: String {
        guard connected else { return "手入力" }
        if mode == .api { return "公式API" }
        return provider == .chatGPT ? "Codex CLI" : "Claude Code statusLine"
    }
}

// Browser activation may dismiss Scrim's overlay. The login must outlive the sheet.
@MainActor private final class AIUsageLogin: ObservableObject {
    static let shared = AIUsageLogin()
    static let storageKey = "aiUsageAccounts.v1"
    @Published private(set) var pending = false
    @Published private(set) var error: String?
    private var task: Task<Void, Never>?
    private var attempt: UUID?

    func start(account: AIUsageAccount, existing: Bool) {
        guard attempt == nil else { return }
        let id = UUID()
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Scrim/Codex Accounts")
            .appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            self.error = "ログイン用フォルダを作成できません。"
            return
        }
        error = nil
        attempt = id
        pending = true
        task = Task { @MainActor in
            var keep = false
            defer {
                if !keep { try? FileManager.default.removeItem(at: home) }
                if attempt == id { attempt = nil; pending = false; task = nil }
            }
            do {
                try await AIUsageCodex.login(home: home.path) { url in
                    Task { @MainActor in
                        guard self.attempt == id else { return }
                        if !NSWorkspace.shared.open(url) {
                            self.cancel()
                            self.error = "ログイン画面をブラウザで開けませんでした。"
                        }
                    }
                }
                try Task.checkCancellation()
                guard attempt == id else { return }
                let defaults = UserDefaults.standard
                var accounts = try defaults.data(forKey: Self.storageKey).map {
                    try JSONDecoder().decode([AIUsageAccount].self, from: $0)
                } ?? []
                if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                    accounts[index].scope = home.path
                    accounts[index].name = account.name
                    accounts[index].automatic = true
                } else if !existing {
                    var updated = account
                    updated.scope = home.path
                    accounts.append(updated)
                } else {
                    self.error = "接続先のアカウントが削除されています。"
                    return
                }
                defaults.set(try JSONEncoder().encode(accounts), forKey: Self.storageKey)
                keep = true
            } catch is CancellationError {
                return
            } catch {
                if attempt == id {
                    self.error = (error as? AIUsageSourceError)?.errorDescription ?? "ChatGPTのログインを完了できませんでした。"
                }
            }
        }
    }

    func cancel() {
        attempt = nil
        pending = false
        task?.cancel()
        task = nil
    }
}

private struct AIUsageReading: Sendable {
    let metrics: [AIUsageMetric]
    let date: Date
    var identity: String? = nil
}

struct AIUsagePanel: View {
    let active: Bool
    let openWebLink: (URL) -> Void
    var refreshRequest = 0
    @AppStorage(AIUsageLogin.storageKey) private var saved = Data()
    @ObservedObject private var login = AIUsageLogin.shared
    @State private var selected: UUID?
    @State private var edited: AIUsageAccount?
    @State private var readings: [UUID: AIUsageReading] = [:]
    @State private var errors: [UUID: String] = [:]
    @State private var lastScopes: [UUID: String] = [:]
    @State private var loading = false
    @State private var revision = 0

    private var accounts: [AIUsageAccount] { (try? JSONDecoder().decode([AIUsageAccount].self, from: saved)) ?? [] }
    private var visible: [AIUsageAccount] { accounts.filter { selected == nil || selected == $0.id } }
    private struct Refresh: Equatable { let active: Bool; let saved: Data; let revision: Int; let request: Int }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("AI利用状況").font(.headline)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help("利用状況を更新").accessibilityLabel("利用状況を更新").disabled(loading || !active)
                Button { edited = AIUsageAccount() } label: { Image(systemName: "plus") }
                    .help("アカウントを追加").accessibilityLabel("アカウントを追加")
            }.buttonStyle(.borderless)
            if login.pending {
                HStack {
                    Text("ブラウザでのログインを待っています…").font(.caption)
                    Spacer()
                    Button("中止") { login.cancel() }.controlSize(.small)
                }
            } else if let error = login.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            if accounts.count > 1 {
                Picker("アカウント", selection: $selected) {
                    Text("すべてのアカウント").tag(UUID?.none)
                    ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if accounts.isEmpty {
                        Text("使っているアカウントを追加").font(.subheadline.bold())
                        Text("ChatGPT・Claude・Grokの利用枠とAPI支出を、個人用・仕事用などに分けて表示できます。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("アカウントを追加") { edited = AIUsageAccount() }
                    } else {
                        ForEach(visible) { card($0) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(12)
            .sheet(item: $edited) { account in
                AIUsageAccountEditor(account: account, existing: accounts.contains { $0.id == account.id }) {
                    edited = nil
                } save: { updated in
                    var next = accounts
                    if let index = next.firstIndex(where: { $0.id == updated.id }) { next[index] = updated }
                    else { next.append(updated); selected = nil }
                    readings[updated.id] = nil
                    errors[updated.id] = nil
                    persist(next)
                    revision += 1
                    edited = nil
                } remove: { id in
                    persist(accounts.filter { $0.id != id })
                    readings[id] = nil
                    errors[id] = nil
                    if selected == id { selected = nil }
                    edited = nil
                }
            }
            .task(id: Refresh(active: active, saved: saved, revision: revision, request: refreshRequest)) {
                guard active else { loading = false; return }
                while !Task.isCancelled {
                    await refresh(connectedAccounts: accounts.filter(\.connected))
                    do { try await Task.sleep(for: .seconds(300)) } catch { break }
                }
            }
    }

    private func persist(_ next: [AIUsageAccount]) {
        if let data = try? JSONEncoder().encode(next) { saved = data }
    }

    private func card(_ account: AIUsageAccount) -> some View {
        let reading = account.connected ? readings[account.id] : account.notedAt.map { AIUsageReading(metrics: account.manual, date: $0) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).font(.subheadline.bold())
                    Text("\(account.provider.rawValue) · \(account.mode.rawValue)").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { openWebLink(account.provider.dashboard(api: account.mode == .api)) } label: {
                    Image(systemName: "arrow.up.right.square")
                }.help("公式の利用状況を開く").accessibilityLabel("公式の利用状況を開く")
                Button { edited = account } label: { Image(systemName: "slider.horizontal.3") }
                    .help("アカウントを編集").accessibilityLabel("\(account.name)を編集")
            }.buttonStyle(.borderless)
            if let reading, !reading.metrics.isEmpty {
                if let identity = reading.identity {
                    Text(identity).font(.caption2).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(reading.metrics) { row($0, now: context.date) }
                    }
                }
                Text("\(account.source) · \(reading.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if errors[account.id] == nil {
                Text(account.connected ? "利用状況の取得待ち" : "数値は未入力です")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if account.connected, let error = errors[account.id] {
                Text(reading == nil ? error : "前回の値を表示中 · \(error)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func row(_ metric: AIUsageMetric, now: Date) -> some View {
        let expired = metric.resetsAt.map { $0 <= now } ?? false
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric.title)
                Spacer(minLength: 4)
                Text(amount(metric)).monospacedDigit()
            }.font(.caption)
            if let fraction = metric.fraction { ProgressView(value: fraction).controlSize(.small).opacity(expired ? 0.45 : 1) }
            if let reset = metric.resetsAt {
                Text(expired ? "期間終了 · 更新待ち" : "期間終了 \(reset.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func amount(_ metric: AIUsageMetric) -> String {
        switch metric.unit {
        case .percent: return metric.used.formatted(.number.precision(.fractionLength(0...1))) + "% 使用"
        case .usd:
            let usd = FloatingPointFormatStyle<Double>.Currency(code: "USD")
            let value = metric.used.formatted(usd)
            return metric.limit.map { "\(value) / \($0.formatted(usd))" } ?? value
        }
    }

    @MainActor private func refresh(connectedAccounts: [AIUsageAccount]) async {
        let scopes = Dictionary(uniqueKeysWithValues: connectedAccounts.map { ($0.id, $0.scope) })
        readings = readings.filter { scopes[$0.key] != nil && scopes[$0.key] == lastScopes[$0.key] }
        errors = errors.filter { scopes[$0.key] != nil && scopes[$0.key] == lastScopes[$0.key] }
        lastScopes = scopes
        guard !connectedAccounts.isEmpty else { loading = false; return }
        loading = true
        await withTaskGroup(of: (UUID, Result<AIUsageReading, Error>).self) { group in
            for account in connectedAccounts {
                group.addTask {
                    do { return (account.id, .success(try await Self.fetch(account))) }
                    catch { return (account.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                guard !Task.isCancelled else { continue }
                switch result {
                case .success(let reading): readings[id] = reading; errors[id] = nil
                case .failure(let error):
                    errors[id] = (error as? AIUsageSourceError)?.errorDescription ?? "利用状況を取得できません。接続先と設定を確認してください。"
                }
            }
        }
        if !Task.isCancelled { loading = false }
    }

    nonisolated private static func fetch(_ account: AIUsageAccount) async throws -> AIUsageReading {
        let now = Date()
        let metrics: [AIUsageMetric]
        var date = now
        var identity: String?
        if account.mode == .api {
            guard let key = AIUsageKeys.read(account.id) else { throw AIUsageSourceError.missingKey }
            switch account.provider {
            case .chatGPT: metrics = try await AIUsageBilling.live.openAI(key: key, project: account.scope, budget: account.budget, now: now)
            case .claude: metrics = try await AIUsageBilling.live.claude(key: key, workspace: account.scope, budget: account.budget, now: now)
            case .grok: metrics = try await AIUsageBilling.live.grok(key: key, team: account.scope, budget: account.budget, now: now)
            }
        } else if account.provider == .chatGPT {
            let result = try await AIUsageCodex.read(home: account.scope)
            metrics = result.metrics
            identity = result.account
        } else {
            let url = URL(fileURLWithPath: (account.scope as NSString).expandingTildeInPath)
            guard !account.scope.isEmpty, let metadata = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  metadata.isRegularFile == true, let size = metadata.fileSize, size <= 65_536,
                  let modified = metadata.contentModificationDate, let data = try? Data(contentsOf: url) else { throw AIUsageSourceError.file }
            date = modified
            metrics = try AIUsagePayload.claudeStatus(data)
        }
        guard !metrics.isEmpty else { throw AIUsageSourceError.empty }
        return AIUsageReading(metrics: metrics, date: date, identity: identity)
    }
}

private struct AIUsageAccountEditor: View {
    @State private var account: AIUsageAccount
    private let initialManual: [AIUsageMetric]
    let existing: Bool
    let close: () -> Void
    let save: (AIUsageAccount) -> Void
    let remove: (UUID) -> Void
    @State private var key = ""
    @State private var error = ""
    @State private var confirmsRemoval = false
    @ObservedObject private var login = AIUsageLogin.shared

    init(account: AIUsageAccount, existing: Bool, close: @escaping () -> Void,
         save: @escaping (AIUsageAccount) -> Void, remove: @escaping (UUID) -> Void) {
        _account = State(initialValue: account)
        initialManual = account.manual
        self.existing = existing; self.close = close; self.save = save; self.remove = remove
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing ? "アカウントを編集" : "アカウントを追加").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("表示名（例：仕事用）", text: $account.name)
                    Picker("サービス", selection: $account.provider) {
                        ForEach(AIUsageProvider.allCases) { Text($0.rawValue).tag($0) }
                    }.disabled(existing)
                    Picker("契約", selection: $account.mode) {
                        ForEach(AIUsageMode.allCases) { Text($0.rawValue).tag($0) }
                    }.disabled(existing)
                    if account.canConnect { Toggle("自動取得", isOn: $account.automatic) }
                    if account.connected { connection } else { manual }
                }.padding(2)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                if existing { Button("削除", role: .destructive) { confirmsRemoval = true } }
                Spacer()
                Button("キャンセル", action: close).keyboardShortcut(.cancelAction)
                Button("保存", action: commit).keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 450, height: 385)
            .confirmationDialog("このアカウントを削除しますか？", isPresented: $confirmsRemoval) {
                Button("削除", role: .destructive) {
                    guard account.mode != .api || AIUsageKeys.delete(account.id) else {
                        error = "キーチェーンからキーを削除できません。"; return
                    }
                    remove(account.id)
                }
            }
    }

    @ViewBuilder private var connection: some View {
        if account.mode == .api {
            switch account.provider {
            case .chatGPT:
                TextField("OpenAI プロジェクトID（空欄なら組織全体）", text: $account.scope)
                Text("ChatGPTの会社ワークスペースとは別の接続です。OpenAI公式APIのURLは自動設定されます。")
                    .font(.caption).foregroundStyle(.secondary)
                Link("API Platformで組織と利用状況を確認", destination: URL(string: "https://platform.openai.com/usage")!)
            case .claude: TextField("Claude ワークスペースID（空欄なら組織全体）", text: $account.scope)
            case .grok: TextField("xAI チームID（必須）", text: $account.scope)
            }
            SecureField(existing ? "管理キー（空欄なら変更なし）" : "管理キー", text: $key)
            TextField("比較用の月次予算（任意、USD）", value: $account.budget, format: .number)
            Text("通常の推論キーではなく管理キーを登録します。比較用予算はScrim内の表示専用です。")
                .font(.caption).foregroundStyle(.secondary)
        } else if account.provider == .chatGPT {
            if !login.pending {
                Button("ChatGPTでログイン", action: startLogin)
                Text("ブラウザでログインすると、このアカウントが保存され、利用状況が表示されます。Codex CLIのインストールが必要です。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack { ProgressView().controlSize(.small); Text("ブラウザでのログインを待っています…") }
            }
            DisclosureGroup("既存のCodexプロファイルを使う") {
                TextField("CODEX_HOME（空欄なら ~/.codex）", text: $account.scope)
            }
        } else {
            Button("Claude Codeで接続", action: connectClaude)
            Text("ターミナルで公式Claude Codeにログインします。そのセッションで最初の応答があると、利用枠がパネルに表示されます。既存のClaude Code設定は変更しません。")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("既存のstatusLine出力を使う") {
                TextField("出力ファイル（絶対パス）", text: $account.scope)
            }
        }
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("公式画面で確認した数値を登録します。").font(.caption).foregroundStyle(.secondary)
            ForEach($account.manual) { $metric in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField("枠の名前", text: $metric.title)
                        Button(role: .destructive) { account.manual.removeAll { $0.id == metric.id } } label: {
                            Image(systemName: "minus.circle")
                        }.accessibilityLabel("利用枠を削除")
                    }
                    if account.mode == .subscription {
                        Picker("種類", selection: $metric.unit) {
                            Text("使用率").tag(AIUsageMetric.Unit.percent)
                            Text("追加支出").tag(AIUsageMetric.Unit.usd)
                        }.pickerStyle(.segmented)
                    }
                    HStack {
                        TextField(metric.unit == .percent ? "使用率（%）" : "支出（USD）", value: $metric.used, format: .number)
                        if metric.unit == .usd { TextField("予算（USD、任意）", value: $metric.limit, format: .number) }
                    }
                    Toggle("期間終了日時を表示", isOn: Binding(get: { metric.resetsAt != nil },
                                                         set: { metric.resetsAt = $0 ? Date() : nil }))
                    if metric.resetsAt != nil {
                        DatePicker("期間終了", selection: Binding(get: { metric.resetsAt ?? Date() }, set: { metric.resetsAt = $0 }))
                    }
                }.padding(6).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            Button("利用枠を追加") {
                let api = account.mode == .api
                account.manual.append(.init(id: UUID().uuidString, title: api ? "今月のAPI支出" : "利用枠",
                                            used: 0, unit: api ? .usd : .percent))
            }
        }
    }

    @MainActor private func startLogin() {
        var updated = account
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.name.isEmpty else { error = "先に表示名を入力してください。"; return }
        login.start(account: updated, existing: existing)
        if login.pending { close() }
        else { error = login.error ?? "ログインを開始できませんでした。" }
    }

    @MainActor private func connectClaude() {
        var updated = account
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.name.isEmpty else { error = "先に表示名を入力してください。"; return }
        do {
            let connection = try AIUsageClaudeConnection.prepare(id: updated.id)
            guard NSWorkspace.shared.open(connection.launcher) else {
                error = "Claude Codeをターミナルで開けませんでした。"
                return
            }
            updated.scope = connection.output.path
            save(updated)
        } catch {
            self.error = (error as? AIUsageSourceError)?.errorDescription ?? "Claude Codeの接続を準備できませんでした。"
        }
    }

    private func commit() {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        account.name = trim(account.name)
        account.scope = trim(account.scope)
        guard !account.name.isEmpty else { error = "表示名を入力してください。"; return }
        if account.connected, account.mode == .api {
            if let budget = account.budget, !budget.isFinite || budget <= 0 {
                error = "予算には正の金額を入力してください。"; return
            }
            if account.provider == .grok, account.scope.isEmpty { error = "チームIDを入力してください。"; return }
            let secret = trim(key)
            if !secret.isEmpty {
                guard !secret.contains(where: \.isWhitespace), AIUsageKeys.save(secret, id: account.id) else {
                    error = "管理キーをキーチェーンに保存できません。"; return
                }
            } else if AIUsageKeys.read(account.id) == nil {
                error = "管理キーを入力してください。"; return
            }
        } else if account.connected {
            let expanded = (account.scope as NSString).expandingTildeInPath
            let valid = expanded.hasPrefix("/") || (account.provider == .chatGPT && account.scope.isEmpty)
            guard valid else { error = "絶対パスを入力してください。"; return }
        } else {
            for metric in account.manual {
                guard !trim(metric.title).isEmpty, metric.used.isFinite, metric.used >= 0,
                      metric.unit != .percent || metric.used <= 100,
                      metric.limit.map({ $0.isFinite && $0 > 0 }) ?? true else {
                    error = "利用枠の名前と有効な数値を入力してください。"; return
                }
            }
            if account.manual.isEmpty { account.notedAt = nil }
            else if account.manual != initialManual || account.notedAt == nil { account.notedAt = Date() }
        }
        save(account)
    }
}
