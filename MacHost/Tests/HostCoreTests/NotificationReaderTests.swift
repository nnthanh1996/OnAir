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
        #expect(b.lastRecId == 4)
        let g = b.events.first { $0.grouped == 2 }
        #expect(g?.body == "2" && g?.id == "rec:2")
    }

    @Test func clockSkewedDatesAreClamped() throws {
        let t = now.timeIntervalSinceReferenceDate
        let d = try NotificationDB.make(in: dir(), rows: [("a", "future", "", t + 86_400 * 365, nil), ("a", "ancient", "", -5, nil)])
        let b = try reader(d).read(after: 0, now: now)
        #expect(b.events.allSatisfy { $0.date <= now && $0.date >= Date(timeIntervalSinceReferenceDate: 0) })
    }

    @Test func resumingFromLastRecIdYieldsNothing() throws {
        let d = try NotificationDB.make(in: dir(), rows: [("a", "one", "", now.timeIntervalSinceReferenceDate, nil)])
        let r = reader(d)
        _ = try r.read(after: 0, now: now)
        #expect(try r.read(after: 1, now: now).events.isEmpty)
    }

    @Test func hugeAndEmojiBodiesAreKeptWithoutCrashing() throws {
        let big = String(repeating: "👩‍👩‍👧‍👦a", count: 20_000)
        let d = try NotificationDB.make(in: dir(), rows: [("a", "t", big, now.timeIntervalSinceReferenceDate, nil)])
        let e = try reader(d).read(after: 0, now: now).events[0]
        #expect(e.body.count == 4_000 && big.hasPrefix(e.body))
    }

    @Test func missingDirectoryIsNoAccessAndWrongSchemaIsReported() throws {
        #expect(throws: NotificationReader.Failure.noAccess) { try reader(dir()).read(after: 0, now: now) }
        let d = dir(); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var h: OpaquePointer?; sqlite3_open(d.appending(path: "db").path, &h)
        sqlite3_exec(h, "CREATE TABLE other (x INTEGER)", nil, nil, nil); sqlite3_close(h)
        #expect(throws: NotificationReader.Failure.schemaChanged) { try reader(d).read(after: 0, now: now) }
    }

    @Test func allSkippedOrExcludedBatchStillAdvances() throws {
        let t = now.timeIntervalSinceReferenceDate
        let d = try NotificationDB.make(in: dir(), rows: [
            ("a", nil, nil, t, Data([1, 2])), ("com.alannguyen.onair", "Me", "x", t, nil)])
        let b = try reader(d).read(after: 0, now: now)
        #expect(b.events.isEmpty && b.lastRecId == 2)
    }

    @Test func tempFolderIsRemovedOnSuccessAndOnFailure() throws {
        let ok = try NotificationDB.make(in: dir(), rows: [("a", "t", "b", now.timeIntervalSinceReferenceDate, nil)])
        let root = dir()
        let okReader = NotificationReader(directory: ok, tempRoot: root)
        _ = try okReader.read(after: 0, now: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["onair-notif-snapshots"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: okReader.snapshotRoot.path).isEmpty)

        let bad = dir(); try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        var h: OpaquePointer?; sqlite3_open(bad.appending(path: "db").path, &h)
        sqlite3_exec(h, "CREATE TABLE other (x INTEGER)", nil, nil, nil); sqlite3_close(h)
        let badReader = NotificationReader(directory: bad, tempRoot: dir())
        #expect(throws: NotificationReader.Failure.schemaChanged) {
            try badReader.read(after: 0, now: now)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: badReader.snapshotRoot.path).isEmpty)
    }

    @Test func snapshotFolderIsOwnerOnlyEvenIfItAlreadyExisted() throws {
        let d = try NotificationDB.make(in: dir(), rows: [("a", "t", "b", now.timeIntervalSinceReferenceDate, nil)])
        let r = NotificationReader(directory: d, tempRoot: dir())
        try FileManager.default.createDirectory(at: r.snapshotRoot, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        _ = try r.read(after: 0, now: now)
        let mode = try FileManager.default.attributesOfItem(atPath: r.snapshotRoot.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func sweepRemovesOnlyStaleSnapshotsLeftByACrash() throws {
        let fm = FileManager.default
        let r = NotificationReader(directory: URL(filePath: "/nonexistent"), tempRoot: dir())
        #expect(r.sweepStaleSnapshots() == 0) // no folder yet: nothing to do, nothing created
        #expect(!fm.fileExists(atPath: r.snapshotRoot.path))

        let stale = r.snapshotRoot.appending(path: UUID().uuidString)
        let fresh = r.snapshotRoot.appending(path: UUID().uuidString)
        for folder in [stale, fresh] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data("copy".utf8).write(to: folder.appending(path: "db"))
        }
        try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-NotificationReader.staleSnapshotAge - 60)],
                             ofItemAtPath: stale.path)
        #expect(r.sweepStaleSnapshots() == 1)
        #expect(!fm.fileExists(atPath: stale.path))
        #expect(fm.fileExists(atPath: fresh.appending(path: "db").path))
    }

    @Test func originalDatabaseIsNotModified() throws {
        let d = try NotificationDB.make(in: dir(), rows: [("a", "t", "b", now.timeIntervalSinceReferenceDate, nil)])
        let url = d.appending(path: "db")
        let before = try Data(contentsOf: url)
        let mtime = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        _ = try reader(d).read(after: 0, now: now)
        #expect(try Data(contentsOf: url) == before)
        #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == mtime)
    }

    @Test func uncheckpointedWalRowsAreRead() throws {
        let d = dir(); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var h: OpaquePointer?; sqlite3_open(d.appending(path: "db").path, &h)
        defer { sqlite3_close(h) }
        sqlite3_exec(h, """
        PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
        CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier TEXT);
        CREATE TABLE record (rec_id INTEGER PRIMARY KEY AUTOINCREMENT, app_id INTEGER, uuid BLOB, data BLOB, delivered_date REAL);
        INSERT INTO app VALUES (1, 'a');
        """, nil, nil, nil)
        let blob = NotificationDB.plist(title: "walrow", body: "b", date: now.timeIntervalSinceReferenceDate)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(h, "INSERT INTO record (app_id, data, delivered_date) VALUES (1, ?, ?)", -1, &stmt, nil)
        blob.withUnsafeBytes { _ = sqlite3_bind_blob(stmt, 1, $0.baseAddress, Int32(blob.count), nil) }
        sqlite3_bind_double(stmt, 2, now.timeIntervalSinceReferenceDate)
        sqlite3_step(stmt); sqlite3_finalize(stmt)
        #expect(FileManager.default.fileExists(atPath: d.appending(path: "db-wal").path))
        #expect(try reader(d).read(after: 0, now: now).events.map(\.title) == ["walrow"])
    }

    @Test func changeStampTracksTheDatabaseFiles() throws {
        #expect(reader(dir()).changeStamp() == nil)
        let d = try NotificationDB.make(in: dir(), rows: [])
        let mtime = try d.appending(path: "db").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        let stamp = try #require(reader(d).changeStamp())
        #expect(stamp >= mtime)
    }

    @Test func unreadableDatabaseFileIsNoAccess() throws {
        let d = try NotificationDB.make(in: dir(), rows: [])
        let url = d.appending(path: "db")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #expect(throws: NotificationReader.Failure.noAccess) { try reader(d).read(after: 0, now: now) }
    }

    // MARK: - First-launch seed and access check (fixtures only: never the real database)

    @Test func newestRecIdIsTheHighestRowIncludingSkippedOnes() throws {
        let d = try NotificationDB.make(in: dir(), rows: [
            ("com.slack", "Ann", "Lunch?", now.timeIntervalSinceReferenceDate - 60, nil),
            ("com.apple.mail", "Bob", "Invoice", now.timeIntervalSinceReferenceDate - 30, nil),
            ("com.alannguyen.onair", "Own", "skip", now.timeIntervalSinceReferenceDate, nil),
            ("x", nil, nil, now.timeIntervalSinceReferenceDate, Data([0xde, 0xad]))])
        #expect(try reader(d).newestRecId() == 4)
    }

    @Test func newestRecIdOfAnEmptyDatabaseIsZero() throws {
        let d = try NotificationDB.make(in: dir(), rows: [])
        #expect(try reader(d).newestRecId() == 0)
    }

    @Test func newestRecIdFailures() throws {
        #expect(throws: NotificationReader.Failure.noAccess) { try reader(dir()).newestRecId() }
        let d = dir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var h: OpaquePointer?
        sqlite3_open(d.appending(path: "db").path, &h)
        sqlite3_exec(h, "CREATE TABLE other (x INTEGER);", nil, nil, nil)
        sqlite3_close(h)
        #expect(throws: NotificationReader.Failure.schemaChanged) { try reader(d).newestRecId() }
    }

    @Test func hasAccessFollowsWhetherTheDatabaseCanBeRead() throws {
        #expect(!reader(dir()).hasAccess())
        let d = try NotificationDB.make(in: dir(), rows: [("com.slack", "Ann", "Hi", now.timeIntervalSinceReferenceDate, nil)])
        #expect(reader(d).hasAccess())
        let url = d.appending(path: "db")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #expect(!reader(d).hasAccess())
    }

    @Test func aMovedSchemaStillCountsAsAccess() throws {
        let d = dir()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var h: OpaquePointer?
        sqlite3_open(d.appending(path: "db").path, &h)
        sqlite3_exec(h, "CREATE TABLE other (x INTEGER);", nil, nil, nil)
        sqlite3_close(h)
        #expect(reader(d).hasAccess())
    }

    // MARK: - Privacy refusals (TCC): access(2) says readable, the copy is refused

    @Test func refusedCopyIsNoAccessNotUnreadable() throws {
        guard getuid() != 0 else { return } // root ignores file modes; nothing to check
        let d = try NotificationDB.make(in: dir(), rows: [("com.slack", "Ann", "Hi", now.timeIntervalSinceReferenceDate, nil)])
        // `db` stays readable, so the access(2) pre-check passes; copying the WAL is refused.
        let wal = d.appending(path: "db-wal")
        #expect(FileManager.default.createFile(atPath: wal.path, contents: Data(), attributes: [.posixPermissions: 0o000]))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: wal.path) }
        #expect(FileManager.default.isReadableFile(atPath: d.appending(path: "db").path))

        #expect(throws: NotificationReader.Failure.noAccess) { try reader(d).read(after: 0, now: now) }
        #expect(throws: NotificationReader.Failure.noAccess) { try reader(d).newestRecId() }
        // What Permissions' default Full Disk Access check calls: must say denied.
        #expect(!reader(d).hasAccess())
    }

    @Test func permissionErrorsAreRecognised() {
        #expect(NotificationReader.isPermissionDenied(CocoaError(.fileReadNoPermission)))
        #expect(NotificationReader.isPermissionDenied(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        #expect(NotificationReader.isPermissionDenied(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))))
        #expect(NotificationReader.isPermissionDenied(NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadUnknown.rawValue,
                                                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])))
        #expect(!NotificationReader.isPermissionDenied(CocoaError(.fileReadCorruptFile)))
        #expect(!NotificationReader.isPermissionDenied(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
    }
}
