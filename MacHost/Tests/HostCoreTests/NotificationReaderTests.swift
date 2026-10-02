import Foundation
import SQLite3
import Testing
@testable import HostCore

struct NotificationReaderTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func dir() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
    func reader(_ d: URL) -> NotificationReader { NotificationReader(directory: d, tempRoot: dir()) }

    @Test func readsRowsAfterTheResumePoint() throws {
        let d = try NotificationDB.make(in: dir(), rows: [
            ("com.slack", "Ann", "Lunch?", now.timeIntervalSinceReferenceDate - 60, nil),
            ("com.apple.mail", "Bob", "Invoice", now.timeIntervalSinceReferenceDate - 30, nil)])
        let all = try reader(d).read(after: 0, now: now)
        #expect(all.events.map(\.title) == ["Ann", "Bob"] && all.lastRecId == 2)
        #expect(all.events[0].bundleID == "com.slack" && all.events[0].body == "Lunch?")
        #expect(try reader(d).read(after: 1, now: now).events.map(\.title) == ["Bob"])
        #expect(try reader(d).read(after: 2, now: now).events.isEmpty)
    }

    @Test func emptyDatabaseKeepsTheResumePoint() throws {
        let d = try NotificationDB.make(in: dir(), rows: [])
        let b = try reader(d).read(after: 17, now: now)
        #expect(b.events.isEmpty && b.lastRecId == 17)
    }

    @Test func badRowIsSkippedNotFatal() throws {
        let d = try NotificationDB.make(in: dir(), rows: [
            ("a", nil, nil, now.timeIntervalSinceReferenceDate, Data([0xde, 0xad])),
            ("a", "ok", "fine", now.timeIntervalSinceReferenceDate, nil)])
        let b = try reader(d).read(after: 0, now: now)
        #expect(b.events.map(\.title) == ["ok"] && b.lastRecId == 2)
    }

    @Test func groupsSameAppWithinTheWindowAndExcludesOwnApp() throws {
        let t = now.timeIntervalSinceReferenceDate
        let d = try NotificationDB.make(in: dir(), rows: [
            ("com.slack", "Ann", "1", t - 10, nil), ("com.slack", "Ann", "2", t - 9, nil),
            ("com.alannguyen.onair", "Me", "x", t - 8, nil), ("com.slack", "Ann", "3", t - 100, nil)])
        let b = try reader(d).read(after: 0, now: now)
        #expect(b.events.count == 2)
        #expect(b.events.first { $0.grouped == 2 } != nil)
        #expect(!b.events.contains { $0.bundleID == "com.alannguyen.onair" })
    }

    @Test func clockSkewedDatesAreClamped() throws {
        let t = now.timeIntervalSinceReferenceDate
        let d = try NotificationDB.make(in: dir(), rows: [("a", "future", "", t + 86_400 * 365, nil), ("a", "ancient", "", -5, nil)])
        let b = try reader(d).read(after: 0, now: now)
        #expect(b.events.allSatisfy { $0.date <= now && $0.date >= Date(timeIntervalSinceReferenceDate: 0) })
    }

    @Test func duplicateRecIdsNeverProduceTwoEvents() throws {
        let d = try NotificationDB.make(in: dir(), rows: [("a", "one", "", now.timeIntervalSinceReferenceDate, nil)])
        let r = reader(d)
        _ = try r.read(after: 0, now: now)
        #expect(try r.read(after: 1, now: now).events.isEmpty)
    }

    @Test func hugeAndEmojiBodiesAreKeptWithoutCrashing() throws {
        let big = String(repeating: "👩‍👩‍👧‍👦a", count: 20_000)
        let d = try NotificationDB.make(in: dir(), rows: [("a", "t", big, now.timeIntervalSinceReferenceDate, nil)])
        let e = try reader(d).read(after: 0, now: now).events[0]
        #expect(e.body.count <= 4_000)
    }

    @Test func missingDirectoryIsNoAccessAndWrongSchemaIsReported() throws {
        #expect(throws: NotificationReader.Failure.noAccess) { try reader(dir()).read(after: 0, now: now) }
        let d = dir(); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var h: OpaquePointer?; sqlite3_open(d.appending(path: "db").path, &h)
        sqlite3_exec(h, "CREATE TABLE other (x INTEGER)", nil, nil, nil); sqlite3_close(h)
        #expect(throws: NotificationReader.Failure.schemaChanged) { try reader(d).read(after: 0, now: now) }
    }
}
