import Foundation

/// Something a machine does by itself at a time of day: start, suspend, shut down or snapshot.
/// Runs while Orbit is open (it lives in the menu bar). A time missed because the Mac was asleep
/// or Orbit was closed is skipped unless it passed only moments ago; nothing starts hours late.
struct ScheduleEntry: Codable, Identifiable, Hashable {
    enum Action: String, Codable, CaseIterable, Identifiable {
        case start, suspend, shutDown, snapshot

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .start: "Start"
            case .suspend: "Suspend"
            case .shutDown: "Shut down"
            case .snapshot: "Take a snapshot"
            }
        }
    }

    var id = UUID()
    var action: Action
    var hour: Int
    var minute: Int
    /// Calendar weekdays: 1 is Sunday through 7 is Saturday.
    var weekdays: Set<Int>
    var lastRunAt: Date?

    init(action: Action = .start, hour: Int = 8, minute: Int = 0, weekdays: Set<Int> = Set(1...7)) {
        self.action = action
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.weekdays = weekdays.filter { (1...7).contains($0) }
    }

    /// How long after its time an entry may still run (a timer that fires late, a short sleep).
    static let grace: TimeInterval = 5 * 60

    /// The most recent time this entry was due, at or before `now`.
    func lastOccurrence(before now: Date, calendar: Calendar = .current) -> Date? {
        for back in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let at = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  at <= now else { continue }
            return at
        }
        return nil
    }

    func isDue(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let occurrence = lastOccurrence(before: now, calendar: calendar),
              now.timeIntervalSince(occurrence) <= Self.grace else { return false }
        return lastRunAt.map { $0 < occurrence } ?? true
    }

    var summary: String {
        let time = String(format: "%d:%02d", hour, minute)
        let symbols = Calendar.current.shortWeekdaySymbols
        let days: String
        if weekdays.count == 7 { days = "every day" }
        else if weekdays == [2, 3, 4, 5, 6] { days = "on weekdays" }
        else { days = "on " + weekdays.sorted().map { symbols[$0 - 1] }.joined(separator: ", ") }
        return "\(action.displayName) at \(time) \(days)"
    }
}

/// Checks every machine's schedule twice a minute.
@MainActor
final class MachineScheduler {
    static let shared = MachineScheduler()
    private var timer: Timer?

    func start(library: VMLibrary = .shared) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in await self.tick(library: library) }
        }
    }

    func tick(library: VMLibrary, now: Date = .now) async {
        for vm in library.vms where !vm.config.isTemplate {
            for index in vm.config.schedule.indices where vm.config.schedule[index].isDue(now: now) {
                // recorded first, so a slow action isn't started twice by the next tick
                vm.config.schedule[index].lastRunAt = now
                await perform(vm.config.schedule[index].action, on: vm)
            }
        }
    }

    func perform(_ action: ScheduleEntry.Action, on vm: VMInstance) async {
        Log.lifecycle.info("Schedule: \(action.rawValue, privacy: .public) \(vm.logID, privacy: .public)")
        guard vm.installStatus == nil else { return }
        switch action {
        case .start:
            // starting asks for Touch ID on a protected machine: nobody is there to answer
            guard vm.state == .stopped, !vm.config.requireAuthentication else { return }
            await vm.start()
        case .suspend:
            guard vm.state == .running else { return }
            if vm.canSuspend { await vm.suspend() } else { await vm.requestStop() }
        case .shutDown:
            guard vm.state == .running || vm.state == .paused else { return }
            await vm.requestStop()
        case .snapshot:
            guard HostInfo.supportsCloning(at: vm.bundle.url), vm.state == .stopped || vm.state == .running else { return }
            await vm.takeSnapshot(named: "Scheduled · \(Date.now.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}
