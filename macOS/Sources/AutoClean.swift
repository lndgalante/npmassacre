import Foundation

/// The keep list contains project folders, never scan indices or paths to delete.
/// It stays valid across reinstalls, resorted scans and absent projects.
struct AutoCleanSchedule: Codable, Equatable, Sendable {
    var enabled = false
    var days = 7
    var nextRun: Date
    var kept: Set<String> = []

    init(now: Date = .now, calendar: Calendar = .current) {
        nextRun = Self.suggestedDate(days: days, now: now, calendar: calendar)
    }

    static func suggestedDate(days: Int, now: Date = .now, calendar: Calendar = .current) -> Date {
        let first = calendar.date(byAdding: .day, value: days, to: now) ?? now
        return calendar.dateInterval(of: .minute, for: first)?.start ?? first
    }

    var frequency: String {
        switch days {
        case 1: "Daily"
        case 7: "Weekly"
        case 14: "Every 2 weeks"
        default: "Every \(days) days"
        }
    }

    var isValid: Bool {
        (1...365).contains(days) && (.distantPast...Date.distantFuture).contains(nextRun)
            && kept.allSatisfy { $0.hasPrefix("/") && !$0.contains("\0") }
    }

    mutating func keep(_ selected: URL) {
        let directory = selected.lastPathComponent == "node_modules" ? selected.deletingLastPathComponent() : selected
        kept.insert(directory.canonicalDirectoryPath)
    }

    func eligible(_ projects: [Project]) -> [Project] {
        Selection.all.projects(in: projects).filter { !kept.contains($0.folder) }
    }

    /// Advance from the previous appointment, preserving local wall time across
    /// daylight saving changes. Missed occurrences produce just one cleanup.
    func nextOccurrence(after now: Date, calendar: Calendar = .current) -> Date? {
        guard isValid, enabled, now >= nextRun else { return nil }
        let elapsed = calendar.dateComponents([.day], from: nextRun, to: now).day ?? 0
        let intervals = max(0, elapsed / days) + 1
        guard let next = calendar.date(byAdding: .day, value: intervals * days, to: nextRun), next > now else {
            return nil
        }
        return next
    }
}

/// One main-actor owner for the timer and preferences. A restricted --root
/// launch has its own schedule and cannot opt the startup disk into cleanup.
@MainActor
final class AutoCleanScheduler {
    private let defaults: UserDefaults
    private let key: String
    private var timer: Timer?
    private(set) var schedule: AutoCleanSchedule
    private(set) var lastRun: String?

    init(root: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "AutoClean.v1.\(root)"
        if let data = defaults.data(forKey: key),
            let saved = try? PropertyListDecoder().decode(AutoCleanSchedule.self, from: data),
            saved.isValid, !root.isEmpty
        {
            schedule = saved
        } else {
            schedule = AutoCleanSchedule()
        }
        lastRun = defaults.string(forKey: "LastRun." + key)
    }

    @discardableResult
    func save(_ proposed: AutoCleanSchedule, now: Date = .now) -> Bool {
        guard proposed.isValid, !proposed.enabled || proposed.nextRun > now,
            let data = try? PropertyListEncoder().encode(proposed)
        else { return false }
        defaults.set(data, forKey: key)
        schedule = proposed
        return true
    }

    /// Claim a run before starting the scan, so simultaneous wake, timer and
    /// launch events cannot each trigger it. Never reuse an old project list.
    func claimDueRun(now: Date = .now, calendar: Calendar = .current) -> AutoCleanSchedule? {
        let due = schedule
        guard let next = due.nextOccurrence(after: now, calendar: calendar) else { return nil }
        var advanced = due
        advanced.nextRun = next
        guard save(advanced, now: now) else { return nil }
        record("Interrupted", at: now)
        return due
    }

    func record(_ result: String, at date: Date = .now) {
        lastRun = "\(date.formatted(date: .abbreviated, time: .shortened)) · \(result)"
        defaults.set(lastRun, forKey: "LastRun." + key)
    }

    func arm(_ action: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        timer = nil
        guard schedule.enabled else { return }
        // Retry shortly if the previous tick coincided with an open menu,
        // a settings edit, or another operation that still owns the scanner.
        let date = max(schedule.nextRun, Date(timeIntervalSinceNow: 5))
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .default)
    }
}
