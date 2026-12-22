import Foundation

/// One thing that is broken or did not run, for the Errors tab.
public struct JobProblem: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        /// The last run failed.
        case failed
        /// The job should have started more than the grace period ago.
        case late
        /// The run finished but its report was not delivered.
        case notDelivered

        public var title: String {
            switch self {
            case .failed: return "Failed"
            case .late: return "Didn't run"
            case .notDelivered: return "Report not delivered"
            }
        }
    }

    public let jobId: String
    public let jobName: String
    public let agentId: String
    public let kind: Kind
    public let detail: String
    /// When it happened (failed run, missed start).
    public let since: Date?

    /// Stable per occurrence: a new failure of the same job is a new problem.
    public var id: String { "\(jobId)|\(kind.rawValue)|\(since.map { String($0.milliseconds) } ?? "-")" }

    public init(jobId: String, jobName: String, agentId: String, kind: Kind, detail: String, since: Date?) {
        self.jobId = jobId
        self.jobName = jobName
        self.agentId = agentId
        self.kind = kind
        self.detail = detail
        self.since = since
    }
}

public enum JobHealth {
    /// A start this much later than planned counts as "didn't run" (same
    /// 10-minute rule the Ops board uses for "overdue").
    public static let lateGrace: TimeInterval = 10 * 60

    /// Problems in the enabled jobs, worst first: failed, didn't run, report
    /// not delivered; newest first within each kind.
    public static func problems(in jobs: [CronJob], now: Date = Date()) -> [JobProblem] {
        var result: [JobProblem] = []
        for job in jobs where job.enabled != false {
            let state = job.state ?? CronJobState()
            let agentId = job.agentId ?? "main"
            let failed = state.lastRunStatus == "error" || job.status == "error"
            if failed {
                let summary = state.lastDiagnosticSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let streak = (state.consecutiveErrors ?? 0) > 1 ? " (\(state.consecutiveErrors!) failures in a row)" : ""
                result.append(JobProblem(
                    jobId: job.id, jobName: job.displayName, agentId: agentId, kind: .failed,
                    detail: (summary.isEmpty ? "The last run failed." : summary) + streak,
                    since: state.lastRunAtMs.map(Date.init(milliseconds:))
                ))
            }
            if state.runningAtMs == nil, let next = state.nextRunAtMs.map(Date.init(milliseconds:)),
               now.timeIntervalSince(next) > lateGrace {
                result.append(JobProblem(
                    jobId: job.id, jobName: job.displayName, agentId: agentId, kind: .late,
                    detail: "It was due \(Self.minutesLate(next, now)) and hasn't started.",
                    since: next
                ))
            }
            if !failed, ["failed", "error"].contains(state.lastDeliveryStatus ?? "") {
                result.append(JobProblem(
                    jobId: job.id, jobName: job.displayName, agentId: agentId, kind: .notDelivered,
                    detail: "It ran, but its report didn't reach Slack.",
                    since: state.lastRunAtMs.map(Date.init(milliseconds:))
                ))
            }
        }
        let order = Dictionary(uniqueKeysWithValues: JobProblem.Kind.allCases.enumerated().map { ($1, $0) })
        return result.sorted {
            if $0.kind != $1.kind { return order[$0.kind]! < order[$1.kind]! }
            return ($0.since ?? .distantPast) > ($1.since ?? .distantPast)
        }
    }

    private static func minutesLate(_ due: Date, _ now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(due) / 60)
        if minutes < 120 { return "\(minutes) minutes ago" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours) hours ago" }
        return "\(hours / 24) days ago"
    }

    /// The message the Errors tab sends to Tech for a problem.
    public static func techMessage(for problem: JobProblem, agentName: String, formatter: DateFormatter) -> String {
        let what: String
        switch problem.kind {
        case .failed: what = "failed"
        case .late: what = "didn't run on time"
        case .notDelivered: what = "ran but didn't deliver its report"
        }
        var lines = [
            "From my Errors tab: the \(agentName) job \"\(problem.jobName)\" \(what).",
            "Detail: \(problem.detail)",
        ]
        if let since = problem.since { lines.append("When: \(formatter.string(from: since))") }
        lines.append("Job id: \(problem.jobId)")
        lines.append("Please find out why, fix it if you can, and tell me what you changed.")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Digest

public enum DigestPeriod: String, CaseIterable, Sendable, Identifiable {
    case today
    case week

    public var id: String { rawValue }
    public var title: String { self == .today ? "Today" : "This week" }

    /// Start of the period in the given calendar: midnight, or Monday midnight.
    public func start(now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .today:
            return calendar.startOfDay(for: now)
        case .week:
            var mondayFirst = calendar
            mondayFirst.firstWeekday = 2
            return mondayFirst.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        }
    }
}
