import Foundation

public struct AIUsageMetric: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var used: Double
    public var limit: Double?
    public var unit: Unit
    public var resetsAt: Date?
    public enum Unit: String, Codable, Sendable { case percent, usd }

    public init(id: String, title: String, used: Double, limit: Double? = nil, unit: Unit, resetsAt: Date? = nil) {
        self.id = id; self.title = title; self.used = used; self.limit = limit; self.unit = unit; self.resetsAt = resetsAt
    }

    public var fraction: Double? {
        guard let total = unit == .percent ? 100 : limit, total > 0, used.isFinite else { return nil }
        return min(1, max(0, used / total))
    }
}

public enum AIUsagePayload {
    public static func utcMonth(containing date: Date) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.dateInterval(of: .month, for: date)!
    }

    public static func codex(_ data: Data) throws -> [AIUsageMetric] {
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
        struct Bucket: Decodable {
            let limitName: String?
            let primary: Window?
            let secondary: Window?
        }
        struct Result: Decodable {
            let rateLimits: Bucket?
            let rateLimitsByLimitId: [String: Bucket]?
        }
        let result = try JSONDecoder().decode(Result.self, from: data)
        var buckets = result.rateLimitsByLimitId ?? [:]
        if buckets["codex"] == nil { buckets["codex"] = result.rateLimits }
        return buckets.keys.sorted().flatMap { id -> [AIUsageMetric] in
            guard let bucket = buckets[id] else { return [] }
            return [bucket.primary, bucket.secondary].enumerated().compactMap { index, window in
                guard let window, window.usedPercent >= 0 else { return nil }
                let duration = window.windowDurationMins.map { mins in
                    if mins % 1440 == 0, mins > 0 { return "\(mins / 1440)日枠" }
                    if mins % 60 == 0, mins > 0 { return "\(mins / 60)時間枠" }
                    return "\(mins)分枠"
                } ?? (index == 0 ? "主利用枠" : "追加利用枠")
                let name = bucket.limitName ?? (id == "codex" ? "ChatGPT / Codex" : id)
                return AIUsageMetric(id: "\(id)-\(index)", title: "\(name) · \(duration)", used: window.usedPercent,
                                     unit: .percent, resetsAt: window.resetsAt.map(Date.init(timeIntervalSince1970:)))
            }
        }
    }

    public static func claudeStatus(_ data: Data) throws -> [AIUsageMetric] {
        struct Window: Decodable {
            let used_percentage: Double?
            let resets_at: Double?
            let used_usd: Double?
            let limit_usd: Double?
        }
        struct Status: Decodable { let rate_limits: [String: Window]? }
        let windows = try JSONDecoder().decode(Status.self, from: data).rate_limits ?? [:]
        return [("five_hour", "5時間枠"), ("seven_day", "週次枠"), ("spend_limit", "ゲートウェイ支出")].compactMap { key, label in
            guard let window = windows[key] else { return nil }
            let reset = window.resets_at.map(Date.init(timeIntervalSince1970:))
            if key == "spend_limit", let used = window.used_usd {
                return AIUsageMetric(id: key, title: label, used: used, limit: window.limit_usd, unit: .usd, resetsAt: reset)
            }
            guard let percent = window.used_percentage, percent >= 0 else { return nil }
            return AIUsageMetric(id: key, title: label, used: percent, unit: .percent, resetsAt: reset)
        }
    }
}
