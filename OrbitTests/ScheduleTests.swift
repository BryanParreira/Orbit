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

struct ReleaseNotesTests {
    @Test func versionsCompareByNumber() {
        #expect(ReleaseNotes.compare("0.1.10", "0.1.9") == .orderedDescending)
        #expect(ReleaseNotes.compare("0.2", "0.2.0") == .orderedSame)
        #expect(ReleaseNotes.compare("0.1.2", "0.1.12") == .orderedAscending)
        #expect(ReleaseNotes.isVersion("0.1.13") && !ReleaseNotes.isVersion("PRIVACY") && !ReleaseNotes.isVersion("../0.1"))
    }

    @Test func announcesOnlyAnUpdateThatHasNotes() {
        let notes = [ReleaseNotes.Entry(version: "0.1.13", markdown: "# x")]
        #expect(ReleaseNotes.versionToAnnounce(current: "0.1.13", lastSeen: nil, available: notes) == nil, "a first launch has nothing to compare with")
        #expect(ReleaseNotes.versionToAnnounce(current: "0.1.13", lastSeen: "0.1.12", available: notes) == "0.1.13")
        #expect(ReleaseNotes.versionToAnnounce(current: "0.1.13", lastSeen: "0.1.13", available: notes) == nil)
        #expect(ReleaseNotes.versionToAnnounce(current: "0.1.14", lastSeen: "0.1.13", available: notes) == nil, "no notes for this version")
    }

    @Test func shippedNotesIncludeEveryVersionFileAndNewestFirst() throws {
        let all = ReleaseNotes.all()
        #expect(!all.isEmpty, "release notes are bundled")
        #expect(all.contains { $0.version == "0.1.13" })
        let versions = all.map(\.version)
        #expect(versions == versions.sorted { ReleaseNotes.compare($0, $1) == .orderedDescending })
    }
}
