import Foundation

/// Owner-only file persistence shared by the host's private JSON files (devices.json,
/// feedback.json). Callers encode their own bytes, so each file's shape stays theirs.
enum PrivateFile {
    /// Writes `data` to `url`: the folder is created (or tightened) to 0700, the bytes go to a
    /// temp file created 0600 from the start, which is then renamed over `url`. The file is never
    /// briefly readable by others and never half-written.
    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // also an older folder
        let temp = dir.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Moves a damaged file aside as `<name><suffix>` (then `<name>.2<suffix>`, `.3`, ...), never
    /// replacing an earlier copy. Returns false when the file couldn't be moved.
    @discardableResult
    static func quarantine(_ url: URL, suffix: String) -> Bool {
        let fm = FileManager.default
        var dest = URL(fileURLWithPath: url.path + suffix)
        var n = 1
        while fm.fileExists(atPath: dest.path) {
            n += 1
            dest = URL(fileURLWithPath: url.path + ".\(n)\(suffix)")
        }
        return (try? fm.moveItem(at: url, to: dest)) != nil
    }
}
