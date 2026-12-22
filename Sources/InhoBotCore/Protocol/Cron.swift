import Foundation

// Scheduled-job (cron) RPC models. `cron.list` needs only
// `operator.read` (core method policy, OpenClaw 2026.12.11). Every field the
// app does not use is ignored, and every field it does use is optional, so a
// newer Gateway that adds or drops fields still decodes.

/// `cron.list` params (subset of `CronListParamsSchema`). `compact` leaves out
/// job payloads (commands, environment), which the app never needs.
public struct CronListParams: Codable, Sendable, Equatable {
    public var limit: Int?
    public var offset: Int?
    public var compact: Bool?

    public init(limit: Int? = 200, offset: Int? = nil, compact: Bool? = true) {
        self.limit = limit
        self.offset = offset
        self.compact = compact
    }
}

public struct CronJobState: Codable, Sendable, Equatable {
    public var nextRunAtMs: Int64?
    public var lastRunAtMs: Int64?
    public var runningAtMs: Int64?
    public var lastRunStatus: String?
    public var lastDiagnosticSummary: String?
    public var lastDeliveryStatus: String?
    public var consecutiveErrors: Int?

    public init(
        nextRunAtMs: Int64? = nil, lastRunAtMs: Int64? = nil, runningAtMs: Int64? = nil,
        lastRunStatus: String? = nil, lastDiagnosticSummary: String? = nil,
        lastDeliveryStatus: String? = nil, consecutiveErrors: Int? = nil
    ) {
        self.nextRunAtMs = nextRunAtMs
        self.lastRunAtMs = lastRunAtMs
        self.runningAtMs = runningAtMs
        self.lastRunStatus = lastRunStatus
        self.lastDiagnosticSummary = lastDiagnosticSummary
        self.lastDeliveryStatus = lastDeliveryStatus
        self.consecutiveErrors = consecutiveErrors
    }
}

/// When a job runs: `cron` (expression), `every` (interval) or `at` (once).
/// Jobs started by a trigger have an empty schedule.
public struct CronSchedule: Codable, Sendable, Equatable {
    public var kind: String?
    public var expr: String?
    public var everyMs: Int64?

    public init(kind: String?, expr: String? = nil, everyMs: Int64? = nil) {
        self.kind = kind
        self.expr = expr
        self.everyMs = everyMs
    }

    public static func cron(_ expr: String) -> CronSchedule { CronSchedule(kind: "cron", expr: expr) }
    public static func every(minutes: Int) -> CronSchedule { CronSchedule(kind: "every", everyMs: Int64(minutes) * 60_000) }
}

public struct CronJob: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var agentId: String?
    public var name: String?
    public var enabled: Bool?
    public var status: String?
    public var schedule: CronSchedule?
    public var state: CronJobState?

    public init(id: String, agentId: String?, name: String?, enabled: Bool? = true, status: String? = nil, schedule: CronSchedule? = nil, state: CronJobState? = nil) {
        self.id = id
        self.agentId = agentId
        self.name = name
        self.enabled = enabled
        self.status = status
        self.schedule = schedule
        self.state = state
    }

    public var displayName: String { name?.isEmpty == false ? name! : id }
}

public struct CronListResult: Codable, Sendable, Equatable {
    public var jobs: [CronJob]
    public var total: Int?
    public var hasMore: Bool?
    public var nextOffset: Int?

    public init(jobs: [CronJob], total: Int? = nil, hasMore: Bool? = nil, nextOffset: Int? = nil) {
        self.jobs = jobs
        self.total = total
        self.hasMore = hasMore
        self.nextOffset = nextOffset
    }
}

extension Date {
    public init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    public var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}
