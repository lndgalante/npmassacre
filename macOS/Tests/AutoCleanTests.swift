import Foundation
import Testing

@testable import MenuBar

@Test func weeklyCleanupKeepsLocalTimeAcrossDSTAndCatchesUpOnce() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    func day(_ day: Int, hour: Int = 9) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour)))
    }
    let march1 = try day(1)
    var plan = AutoCleanSchedule(now: march1, calendar: calendar)
    #expect(!plan.enabled)
    #expect(plan.frequency == "Weekly")
    #expect(plan.days == 7)
    #expect(plan.nextRun == (try day(8)))
    #expect(plan.nextOccurrence(after: try day(20), calendar: calendar) == nil)
    plan.enabled = true
    #expect(plan.nextOccurrence(after: try day(8, hour: 8), calendar: calendar) == nil)
    let onTime = try #require(plan.nextOccurrence(after: day(8), calendar: calendar))
    #expect(onTime == (try day(15)))
    let late = try #require(plan.nextOccurrence(after: day(24), calendar: calendar))
    #expect(late == (try day(29)))
}

@MainActor
@Test func autoCleanOnlyClaimsEachAppointmentOncePerRoot() throws {
    let suite = "npmassacre.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = "/temporary/projects"
    let scheduler = AutoCleanScheduler(root: root, defaults: defaults)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var plan = AutoCleanSchedule(now: now, calendar: calendar)
    plan.kept = [root + "/studio", root + "/work/api"]
    plan.days = 10
    plan.nextRun = now.addingTimeInterval(60)
    #expect(scheduler.save(plan, now: now))
    #expect(scheduler.claimDueRun(now: now.addingTimeInterval(600)) == nil)
    plan.enabled = true
    #expect(scheduler.save(plan, now: now))
    #expect(scheduler.claimDueRun(now: now) == nil)
    let reload = AutoCleanScheduler(root: root, defaults: defaults)
    #expect(reload.schedule == plan)
    #expect(!AutoCleanScheduler(root: "/", defaults: defaults).schedule.enabled)
    let overdue = plan.nextRun.addingTimeInterval(23 * 86400)
    let run = try #require(reload.claimDueRun(now: overdue, calendar: calendar))
    #expect(run == plan)
    #expect(reload.schedule.nextRun == plan.nextRun.addingTimeInterval(30 * 86400))
    #expect(reload.claimDueRun(now: overdue) == nil)
    reload.record("2 cleaned", at: overdue)
    let relaunch = AutoCleanScheduler(root: root, defaults: defaults)
    #expect(relaunch.claimDueRun(now: overdue) == nil)
    #expect(relaunch.lastRun?.contains("2 cleaned") == true)
    #expect(relaunch.schedule.kept == plan.kept)
    plan.enabled = false
    #expect(relaunch.save(plan, now: overdue))
    #expect(!AutoCleanScheduler(root: root, defaults: defaults).schedule.enabled)
}

@MainActor
@Test func invalidPlanCannotStartAutomaticDeletion() throws {
    let suite = "npmassacre.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let scheduler = AutoCleanScheduler(root: "/fixture", defaults: defaults)
    var plan = scheduler.schedule
    plan.enabled = true
    for days in [-1, 0, 366, Int.max] {
        plan.days = days
        #expect(!scheduler.save(plan))
    }
    plan.days = 1
    plan.kept = ["relative/project"]
    #expect(!scheduler.save(plan))
    plan.kept = []
    plan.nextRun = .distantPast
    #expect(!scheduler.save(plan))
    #expect(!scheduler.schedule.enabled)
    #expect(scheduler.claimDueRun(now: .distantFuture) == nil)
}
