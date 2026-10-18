import Foundation
import SQLite3

/// Reads the macOS Notification Center database by copying it (plus WAL) to a temp folder and
/// opening the copy read-only. Notification text is never logged.
public struct NotificationReader: Sendable {
    public enum Failure: Error, Equatable { case noAccess, schemaChanged, unreadable }
    public struct Batch: Sendable, Equatable {
        public var events: [ActivityEvent]
        public var lastRecId: Int64
        public init(events: [ActivityEvent], lastRecId: Int64) {
            self.events = events
            self.lastRecId = lastRecId
        }
    }

    // Schema constants (Step 0 could not verify on this machine: no Full Disk Access).
    static let recordTable = "record"
    static let appTable = "app"
    static let recIdColumn = "rec_id"
    static let recAppIdColumn = "app_id"
    static let dataColumn = "data"
    static let deliveredColumn = "delivered_date"
    static let appIdColumn = "app_id"
    static let identifierColumn = "identifier"
    static let maxBodyLength = 4_000

    public static let defaultDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Group Containers/group.com.apple.usernoted/db2")

    let directory: URL
    let ownBundleID: String
    let tempRoot: URL
    let groupingWindow: TimeInterval

    public init(directory: URL = defaultDirectory, ownBundleID: String = "com.alannguyen.onair",
                tempRoot: URL = FileManager.default.temporaryDirectory, groupingWindow: TimeInterval = 5) {
        self.directory = directory
        self.ownBundleID = ownBundleID
        self.tempRoot = tempRoot
        self.groupingWindow = groupingWindow
    }

    /// Cheap change check: the newest mtime of `db`/`db-wal`.
    public func changeStamp() -> Date? {
        ["db", "db-wal"].compactMap { name -> Date? in
            let url = directory.appending(path: name)
            guard FileManager.default.isReadableFile(atPath: url.path) else { return nil }
            return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }.max()
    }

    private struct Row {
        var recId: Int64
        var bundleID: String?
        var sender: String?
        var title: String
        var body: String
        var date: Date
    }

    /// Whether OnAir can read the notification database (Full Disk Access): it exists and a
    /// read isn't refused. A schema or parse problem still counts as access.
    public func hasAccess() -> Bool {
        guard changeStamp() != nil else { return false }
        do { _ = try read(after: Int64.max) } catch { return error != .noAccess }
        return true
    }

    /// The newest `rec_id` in the database (0 when empty): the resume point on first launch, so
    /// old history isn't ingested.
    public func newestRecId() throws(Failure) -> Int64 {
        try withSnapshot { (handle) throws(Failure) -> Int64 in
            var stmt: OpaquePointer?
            let sql = "SELECT MAX(\(Self.recIdColumn)) FROM \(Self.recordTable)"
            let prep = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
            defer { sqlite3_finalize(stmt) }
            guard prep == SQLITE_OK else {
                throw (prep == SQLITE_NOTADB || prep == SQLITE_CORRUPT) ? .unreadable : .schemaChanged
            }
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw .unreadable }
            return sqlite3_column_int64(stmt, 0) // NULL (empty table) reads as 0
        }
    }

    /// The owner-only folder that holds each snapshot (`<tempRoot>/onair-notif-snapshots/<uuid>`).
    /// Only OnAir writes here, so whatever is left in it after a crash is safe to sweep.
    var snapshotRoot: URL { tempRoot.appending(path: "onair-notif-snapshots") }

    /// How old a leftover snapshot must be before `sweepStaleSnapshots` removes it. Generous,
    /// because another reader may be copying a large database right now and the folder's date
    /// doesn't move while one big file is copied.
    public static let staleSnapshotAge: TimeInterval = 10 * 60

    /// Removes snapshot copies left behind by a crash or kill mid-read (normally each read removes
    /// its own). Only touches `snapshotRoot`; never the real database. Returns how many were removed.
    @discardableResult
    public func sweepStaleSnapshots(now: Date = .now) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: snapshotRoot, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return 0 }
        var removed = 0
        for entry in entries {
            let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let date, now.timeIntervalSince(date) > Self.staleSnapshotAge else { continue }
            if (try? fm.removeItem(at: entry)) != nil { removed += 1 }
        }
        return removed
    }

    /// Copies `db` (plus WAL/SHM) to a private temp folder, opens the copy read-only and hands
    /// the handle to `body`. The copy is removed afterwards.
    private func withSnapshot<T>(_ body: (OpaquePointer?) throws(Failure) -> T) throws(Failure) -> T {
        let source = directory.appending(path: "db")
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw .noAccess }

        let root = snapshotRoot
        let work = root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            for name in ["db", "db-wal", "db-shm"] {
                let from = directory.appending(path: name)
                if FileManager.default.fileExists(atPath: from.path) {
                    try FileManager.default.copyItem(at: from, to: work.appending(path: name))
                }
            }
        } catch {
            // `isReadableFile` (access(2)) ignores macOS privacy (TCC): without Full Disk Access
            // the copy itself is what gets refused, so that is the real "no access" signal.
            throw Self.isPermissionDenied(error) ? .noAccess : .unreadable
        }

        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(work.appending(path: "db").path, &handle, SQLITE_OPEN_READONLY, nil)
        guard opened == SQLITE_OK else {
            sqlite3_close(handle)
            throw opened == SQLITE_PERM || opened == SQLITE_AUTH ? .noAccess : .unreadable
        }
        defer { sqlite3_close(handle) }
        return try body(handle)
    }

    /// A refusal by the file system or privacy controls: Cocoa's no-permission error, or
    /// EPERM/EACCES directly or as the underlying error.
    static func isPermissionDenied(_ error: any Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.fileReadNoPermission.rawValue { return true }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? any Error { return isPermissionDenied(underlying) }
        return false
    }

    /// New rows with `rec_id > after`, parsed, grouped, own app excluded.
    public func read(after: Int64, now: Date = .now) throws(Failure) -> Batch {
        let ownBundleID = self.ownBundleID
        let (rows, lastRecId) = try withSnapshot { (handle) throws(Failure) -> ([Row], Int64) in
            try Self.rows(in: handle, after: after, now: now, ownBundleID: ownBundleID)
        }
        return Batch(events: group(rows), lastRecId: lastRecId)
    }

    /// Rows with `rec_id > after` (own app and unparseable rows skipped) and the highest
    /// `rec_id` seen, skipped rows included.
    private static func rows(in handle: OpaquePointer?, after: Int64, now: Date,
                             ownBundleID: String) throws(Failure) -> ([Row], Int64) {
        let sql = """
        SELECT r.\(Self.recIdColumn), a.\(Self.identifierColumn), r.\(Self.dataColumn), r.\(Self.deliveredColumn) \
        FROM \(Self.recordTable) r LEFT JOIN \(Self.appTable) a ON a.\(Self.appIdColumn) = r.\(Self.recAppIdColumn) \
        WHERE r.\(Self.recIdColumn) > ? ORDER BY r.\(Self.recIdColumn)
        """
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        guard prep == SQLITE_OK else {
            // A file that isn't a database at all is unreadable; missing tables/columns mean the schema moved.
            throw (prep == SQLITE_NOTADB || prep == SQLITE_CORRUPT) ? .unreadable : .schemaChanged
        }
        sqlite3_bind_int64(stmt, 1, after)

        let floor = Date(timeIntervalSinceReferenceDate: 0)
        var rows: [Row] = []
        var lastRecId = after
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw .unreadable }
            let recId = sqlite3_column_int64(stmt, 0)
            lastRecId = max(lastRecId, recId)
            let bundle = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
            guard let blobPtr = sqlite3_column_blob(stmt, 2) else { continue }
            let blob = Data(bytes: blobPtr, count: Int(sqlite3_column_bytes(stmt, 2)))
            guard let plist = try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil),
                  let dict = plist as? [String: Any], let req = dict["req"] as? [String: Any] else { continue }
            let titl = req["titl"] as? String ?? ""
            let subt = req["subt"] as? String
            let body = String((req["body"] as? String ?? "").prefix(Self.maxBodyLength))
            let raw = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 3))
            let date = min(max(raw, floor), now)
            if bundle == ownBundleID { continue }
            rows.append(Row(recId: recId, bundleID: bundle, sender: subt ?? (titl.isEmpty ? nil : titl),
                            title: titl, body: body, date: date))
        }
        return (rows, lastRecId)
    }

    /// Folds bursts from the same app and sender within `groupingWindow` into one event.
    private func group(_ rows: [Row]) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        var i = 0
        while i < rows.count {
            let first = rows[i]
            var last = first
            var count = 1
            var j = i + 1
            while j < rows.count, rows[j].bundleID == first.bundleID, rows[j].sender == first.sender,
                  abs(rows[j].date.timeIntervalSince(first.date)) <= groupingWindow {
                last = rows[j]; count += 1; j += 1
            }
            events.append(ActivityEvent(id: "rec:\(last.recId)", source: .macApp, kind: .notification,
                                        bundleID: last.bundleID, appName: nil, sender: last.sender,
                                        title: last.title, body: last.body, date: last.date, grouped: count))
            i = j
        }
        return events
    }
}
