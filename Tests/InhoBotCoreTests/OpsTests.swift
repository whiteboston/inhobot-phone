import Foundation
import XCTest
@testable import InhoBotCore

final class OpsTests: XCTestCase {
    private var chicago: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    /// Thursday 2026-12-17 3:00 PM Chicago.
    private var now: Date {
        chicago.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15))!
    }

    // MARK: Decoding

    func testDecodesTheGatewaysJobListShape() throws {
        // Field names as `cron.list` returns them on OpenClaw 2026.12.11 (values made up).
        let json = """
        {"jobs":[{"id":"j1","agentId":"nbtx","name":"NBTX channel leads","description":"d","enabled":true,
          "createdAtMs":1,"schedule":{"kind":"cron","expr":"30 6 * * 1,3,5"},"sessionTarget":"isolated",
          "wakeMode":"now","delivery":{"mode":"announce","channel":"slack"},"ownerProfileId":"p",
          "state":{"nextRunAtMs":1766000000000,"lastRunAtMs":1765990000000,"lastRunStatus":"error","lastStatus":"error",
            "lastDurationMs":5,"lastDiagnostics":{},"lastDiagnosticSummary":"Transcript failed","lastDeliveryStatus":"not-requested",
            "consecutiveErrors":1,"consecutiveSkipped":0},
          "updatedAtMs":2,"configRevision":"r","reauthorizationRequired":false,"status":"error","effectiveAgentId":"nbtx"}],
         "snapshotRevision":"s","total":1,"offset":0,"limit":200,"hasMore":false,"nextOffset":null,"deliveryPreviews":{}}
        """
        let result = try JSONDecoder().decode(CronListResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.jobs.count, 1)
        XCTAssertEqual(result.jobs[0].state?.lastRunStatus, "error")
        XCTAssertEqual(result.jobs[0].state?.lastDiagnosticSummary, "Transcript failed")
        XCTAssertEqual(result.hasMore, false)
    }

    // MARK: Errors tab

    func testProblemsListFailuresThenMissedThenUndelivered() {
        let ms = now.milliseconds
        let hour: Int64 = 3_600_000
        let jobs = [
            CronJob(id: "ok", agentId: "main", name: "Fine", state: CronJobState(nextRunAtMs: ms + hour, lastRunAtMs: ms - hour, lastRunStatus: "ok", lastDeliveryStatus: "delivered")),
            CronJob(id: "late", agentId: "nbtx", name: "Late", state: CronJobState(nextRunAtMs: ms - 3 * hour, lastRunStatus: "ok")),
            CronJob(id: "fail", agentId: "sales", name: "Broken", status: "error", state: CronJobState(nextRunAtMs: ms + hour, lastRunAtMs: ms - hour, lastRunStatus: "error", lastDiagnosticSummary: "Boom", consecutiveErrors: 3)),
            CronJob(id: "undelivered", agentId: "qa", name: "Quiet", state: CronJobState(nextRunAtMs: ms + hour, lastRunAtMs: ms - hour, lastRunStatus: "ok", lastDeliveryStatus: "failed")),
            CronJob(id: "running", agentId: "content", name: "Busy", state: CronJobState(nextRunAtMs: ms - 3 * hour, runningAtMs: ms - hour)),
            CronJob(id: "off", agentId: "content", name: "Off", enabled: false, status: "error", state: CronJobState(lastRunStatus: "error")),
            CronJob(id: "slightly-late", agentId: "content", name: "Five minutes", state: CronJobState(nextRunAtMs: ms - 5 * 60_000)),
        ]
        let problems = JobHealth.problems(in: jobs, now: now)
        XCTAssertEqual(problems.map(\.jobId), ["fail", "late", "undelivered"])
        XCTAssertEqual(problems[0].detail, "Boom (3 failures in a row)")
        XCTAssertEqual(problems[1].detail, "It was due 3 hours ago and hasn't started.")
        XCTAssertNotEqual(problems[0].id, JobProblem(jobId: "fail", jobName: "Broken", agentId: "sales", kind: .failed, detail: "", since: now).id,
                          "a later failure of the same job is a new problem")
    }

    func testTechMessageSaysWhatBrokeAndAsksForAFix() {
        let problem = JobProblem(jobId: "j1", jobName: "NBTX channel leads", agentId: "nbtx", kind: .failed, detail: "Transcript failed", since: now)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.timeZone = chicago.timeZone
        let text = JobHealth.techMessage(for: problem, agentName: "NBTX", formatter: formatter)
        XCTAssertTrue(text.contains("the NBTX job \"NBTX channel leads\" failed"))
        XCTAssertTrue(text.contains("Detail: Transcript failed"))
        XCTAssertTrue(text.contains("When: 2026-12-17 15:00"))
        XCTAssertTrue(text.contains("Job id: j1"))
    }

    // MARK: Week

    func testWeekStartsMondayAndTodayAtMidnight() {
        let week = DigestPeriod.week.start(now: now, calendar: chicago)
        XCTAssertEqual(chicago.dateComponents([.year, .month, .day, .hour, .weekday], from: week),
                       DateComponents(year: 2026, month: 12, day: 14, hour: 0, weekday: 2))
        let today = DigestPeriod.today.start(now: now, calendar: chicago)
        XCTAssertEqual(chicago.dateComponents([.day, .hour], from: today), DateComponents(day: 17, hour: 0))
    }

    // MARK: Gateway calls

    func testServiceReadsAllJobsAcrossPagesWithoutPayloads() async throws {
        let jobs = (0..<250).map { CronJob(id: "job\($0)", agentId: "main", name: "Job \($0)") }
        let server = MockGatewayServer(options: .init(cronJobs: jobs))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        _ = try await waitForConnected(client)

        let listed = try await withDeadline { try await service.cronJobs() }
        XCTAssertEqual(listed.count, 250)
        let listCalls = await server.requests(named: "cron.list")
        XCTAssertEqual(listCalls.count, 2)
        XCTAssertEqual(listCalls.first?.params?["compact"]?.boolValue, true, "payloads (commands, env) are never fetched")

        await service.stop()
        await server.shutdown()
    }

    func testMockDataShowsEachKindOfProblem() {
        let problems = JobHealth.problems(in: MockOpsData.jobs(now: now), now: now)
        XCTAssertEqual(Set(problems.map(\.kind)), Set(JobProblem.Kind.allCases))
    }
}
