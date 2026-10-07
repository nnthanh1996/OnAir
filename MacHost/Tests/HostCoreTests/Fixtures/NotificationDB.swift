import Foundation
import SQLite3

enum NotificationDB {
    static func make(in dir: URL, rows: [(app: String, title: String?, body: String?, delivered: Double, raw: Data?)]) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(dir.appending(path: "db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
        CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier TEXT);
        CREATE TABLE record (rec_id INTEGER PRIMARY KEY AUTOINCREMENT, app_id INTEGER, uuid BLOB, data BLOB, delivered_date REAL);
        """, nil, nil, nil)
        var ids: [String: Int] = [:]
        for row in rows {
            if ids[row.app] == nil {
                ids[row.app] = ids.count + 1
                sqlite3_exec(db, "INSERT INTO app (app_id, identifier) VALUES (\(ids[row.app]!), '\(row.app)')", nil, nil, nil)
            }
            let blob = row.raw ?? plist(title: row.title, body: row.body, date: row.delivered)
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO record (app_id, data, delivered_date) VALUES (?, ?, ?)", -1, &stmt, nil)
            sqlite3_bind_int(stmt, 1, Int32(ids[row.app]!))
            blob.withUnsafeBytes { _ = sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32(blob.count), nil) }
            sqlite3_bind_double(stmt, 3, row.delivered)
            sqlite3_step(stmt); sqlite3_finalize(stmt)
        }
        return dir
    }

    static func plist(title: String?, body: String?, date: Double) -> Data {
        var req: [String: Any] = [:]
        if let title { req["titl"] = title }
        if let body { req["body"] = body }
        return try! PropertyListSerialization.data(fromPropertyList: ["req": req, "date": date], format: .binary, options: 0)
    }
}
