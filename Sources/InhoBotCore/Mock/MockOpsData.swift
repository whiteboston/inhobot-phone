import Foundation

/// Sample scheduled jobs for mock mode: mostly healthy, with one failed job,
/// one that didn't run, and one undelivered report, so the Errors tab has
/// something real-looking to show.
public enum MockOpsData {
    public static func jobs(now: Date = Date()) -> [CronJob] {
        let ms = now.milliseconds
        let hour: Int64 = 3_600_000
        func job(_ id: String, _ agent: String, _ name: String, _ schedule: CronSchedule = .cron("0 6 * * *"), last: String = "ok", lastAgo: Int64 = 2, nextIn: Int64 = 20, summary: String? = nil, delivery: String? = "delivered", errors: Int = 0) -> CronJob {
            CronJob(id: id, agentId: agent, name: name, enabled: true, status: last, schedule: schedule, state: CronJobState(
                nextRunAtMs: ms + nextIn * hour, lastRunAtMs: ms - lastAgo * hour, lastRunStatus: last,
                lastDiagnosticSummary: summary, lastDeliveryStatus: delivery, consecutiveErrors: errors
            ))
        }
        return [
            job("main-morning", "main", "Morning brief"),
            job("main-process-watch", "main", "Process watch", .every(minutes: 5), lastAgo: 0, nextIn: 0),
            job("content-blog-night", "content", "Blog night run"),
            job("content-social", "content", "Social posts queue", .cron("0 6,10,14 * * *")),
            job("sales-batch", "sales", "Sales email batch", .cron("0 6,10 * * 1-5"), last: "ok", lastAgo: 3, nextIn: 21),
            job("sales-replies", "sales", "Sales reply check", .cron("0 6,10,14,18 * * *")),
            job("nbtx-leads", "nbtx", "NBTX channel leads (Mon/Wed/Fri 6:30 AM)", .cron("30 6 * * 1,3,5"), last: "error", lastAgo: 5,
                summary: "YouTube transcript fetch failed", delivery: nil, errors: 2),
            CronJob(id: "nbtx-newsletter", agentId: "nbtx", name: "NBTX newsletter test", enabled: true, status: "ok", schedule: .cron("0 19 * * 4"), state: CronJobState(
                nextRunAtMs: ms - 2 * hour, lastRunAtMs: ms - 170 * hour, lastRunStatus: "ok"
            )),
            job("qa-site-health", "qa", "Website health check", .cron("0 6,10 * * *"), delivery: "failed"),
        ]
    }
}
