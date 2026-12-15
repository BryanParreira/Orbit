import Foundation
import Testing
@testable import Orbit

struct ScheduleTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // 15 December 2026 is a Tuesday (weekday 3)

    @Test func dueInsideTheGraceWindowOnlyOnce() {
        var entry = ScheduleEntry(action: .start, hour: 8, minute: 0, weekdays: [3])
        #expect(!entry.isDue(now: date(15, 7, 59), calendar: calendar))
        #expect(entry.isDue(now: date(15, 8, 0), calendar: calendar))
        #expect(entry.isDue(now: date(15, 8, 4), calendar: calendar))
        #expect(!entry.isDue(now: date(15, 8, 6), calendar: calendar), "too late: skipped, not started hours after")
        entry.lastRunAt = date(15, 8, 0)
        #expect(!entry.isDue(now: date(15, 8, 3), calendar: calendar), "already ran")
    }

    @Test func respectsTheChosenDays() {
        let entry = ScheduleEntry(action: .suspend, hour: 23, minute: 30, weekdays: [2, 3, 4, 5, 6])   // Monday to Friday
        #expect(entry.isDue(now: date(15, 23, 31), calendar: calendar))
        #expect(!entry.isDue(now: date(19, 23, 31), calendar: calendar), "Saturday")
        #expect(!ScheduleEntry(action: .start, weekdays: []).isDue(now: date(15, 8, 1), calendar: calendar))
    }

    @Test func nextDayRunsAgainAfterYesterdaysRun() {
        var entry = ScheduleEntry(action: .snapshot, hour: 2, minute: 0)
        entry.lastRunAt = date(14, 2, 0)
        #expect(entry.isDue(now: date(15, 2, 1), calendar: calendar))
    }

    @Test func outOfRangeValuesAreClamped() {
        let entry = ScheduleEntry(action: .start, hour: 99, minute: -4, weekdays: [0, 3, 9])
        #expect(entry.hour == 23 && entry.minute == 0 && entry.weekdays == [3])
    }

    @Test func schedulesSurviveSavingAndOlderFilesLoad() throws {
        var config = VMConfiguration(name: "S", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.schedule = [ScheduleEntry(action: .shutDown, hour: 22, minute: 15, weekdays: [1, 7])]
        let data = try JSONEncoder.orbit.encode(config)
        let loaded = try JSONDecoder.orbit.decode(VMConfiguration.self, from: data)
        #expect(loaded.schedule == config.schedule)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["schedule"] = nil
        let old = try JSONDecoder.orbit.decode(VMConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.schedule.isEmpty)
    }
}
