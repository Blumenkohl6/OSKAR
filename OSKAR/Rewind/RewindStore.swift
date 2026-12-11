#if os(macOS)
import Foundation
import SQLite3
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Ein festgehaltener Moment: Bildschirm (verschlüsselt auf der Platte) plus erkannter Text.
struct RewindFrame: Identifiable, Sendable, Equatable {
    let id: Int64
    let time: Date
    let app: String
    let title: String
    /// Datei/Dokument des Fensters, falls die App es verrät (AXDocument).
    let document: String
    let file: String
}

/// Ein Ereignis der Zeitleiste: App-Wechsel, OSKAR-Aktion, weg/zurück.
struct RewindEvent: Sendable {
    let time: Date
    let kind: String
    let app: String
    let detail: String
}

struct RewindHit: Sendable {
    let frame: RewindFrame
    let snippet: String
}

/// Lokaler Speicher für Rewind: SQLite mit Volltextsuche (FTS5) für Text, Fenster und Apps;
/// Bildschirmfotos als HEIC, mit AES-GCM verschlüsselt (Schlüssel im Schlüsselbund). Nichts verlässt den Mac.
final class RewindStore: @unchecked Sendable {
    static let shared = RewindStore()

    let dir: URL
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let key: SymmetricKey

    init(directory: URL? = nil) {
        dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/Rewind", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("frames"), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // Schlüssel einmal erzeugen und im Schlüsselbund ablegen
        var k = Data(base64Encoded: Keychain.get("rewindKey")) ?? Data()
        if k.count != 32 {
            k = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            Keychain.set("rewindKey", k.base64EncodedString())
        }
        key = SymmetricKey(data: k)
        let path = dir.appendingPathComponent("rewind.sqlite").path
        if sqlite3_open(path, &db) == SQLITE_OK {
            chmod(path, 0o600)
            exec("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS frames(id INTEGER PRIMARY KEY, t REAL, app TEXT, bundle TEXT, title TEXT, document TEXT, file TEXT);
            CREATE INDEX IF NOT EXISTS frames_t ON frames(t);
            CREATE VIRTUAL TABLE IF NOT EXISTS frames_fts USING fts5(text, title, app, tokenize='unicode61 remove_diacritics 2');
            CREATE TABLE IF NOT EXISTS events(t REAL, kind TEXT, app TEXT, detail TEXT);
            CREATE INDEX IF NOT EXISTS events_t ON events(t);
            """)
        }
    }

    // MARK: Schreiben

    /// Speichert einen Moment. `image` ist bereits HEIC-kodiert.
    func addFrame(time: Date, app: String, bundle: String, title: String, document: String, text: String, image: Data) {
        let day = Self.dayString(time)
        let folder = dir.appendingPathComponent("frames/\(day)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(Int(time.timeIntervalSince1970 * 1000)).heic.enc"
        guard let sealed = try? AES.GCM.seal(image, using: key).combined,
              (try? sealed.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return }
        lock.lock(); defer { lock.unlock() }
        run("INSERT INTO frames(t, app, bundle, title, document, file) VALUES(?,?,?,?,?,?)",
            [time.timeIntervalSince1970, app, bundle, title, document, "\(day)/\(name)"])
        let id = sqlite3_last_insert_rowid(db)
        run("INSERT INTO frames_fts(rowid, text, title, app) VALUES(?,?,?,?)", [id, text, title, app])
    }

    func addEvent(_ kind: String, app: String, detail: String, time: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        run("INSERT INTO events(t, kind, app, detail) VALUES(?,?,?,?)", [time.timeIntervalSince1970, kind, app, detail])
    }

    // MARK: Lesen

    /// Volltextsuche (alle Wörter müssen vorkommen, Wortanfänge genügen), neueste zuerst.
    func search(_ query: String, from: Date? = nil, to: Date? = nil, app: String? = nil, limit: Int = 8) -> [RewindHit] {
        let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 }
        var sql = """
        SELECT f.id, f.t, f.app, f.title, f.document, f.file, snippet(frames_fts, 0, '«', '»', '…', 12)
        FROM frames_fts JOIN frames f ON f.id = frames_fts.rowid WHERE 1
        """
        var args: [Any] = []
        if !words.isEmpty {
            sql += " AND frames_fts MATCH ?"
            args.append(words.map { "\"\($0)\"*" }.joined(separator: " "))
        }
        if let from { sql += " AND f.t >= ?"; args.append(from.timeIntervalSince1970) }
        if let to { sql += " AND f.t <= ?"; args.append(to.timeIntervalSince1970) }
        if let app, !app.isEmpty { sql += " AND f.app LIKE ?"; args.append("%\(app)%") }
        sql += " ORDER BY f.t DESC LIMIT \(limit * 4)"
        lock.lock(); defer { lock.unlock() }
        var hits: [RewindHit] = []
        select(sql, args) { st in
            hits.append(RewindHit(frame: Self.frame(st), snippet: Self.text(st, 6)))
        }
        // Gleiche Fenster direkt hintereinander nur einmal
        var out: [RewindHit] = []
        for h in hits where !out.contains(where: { $0.frame.title == h.frame.title && $0.frame.app == h.frame.app && abs($0.frame.time.timeIntervalSince(h.frame.time)) < 600 }) {
            out.append(h)
            if out.count >= limit { break }
        }
        return out
    }

    /// Alle Momente eines Tages (für die Zeitleiste), älteste zuerst.
    func frames(on day: Date) -> [RewindFrame] {
        let start = Calendar.current.startOfDay(for: day), end = start.addingTimeInterval(86400)
        lock.lock(); defer { lock.unlock() }
        var out: [RewindFrame] = []
        select("SELECT id, t, app, title, document, file FROM frames WHERE t >= ? AND t < ? ORDER BY t",
              [start.timeIntervalSince1970, end.timeIntervalSince1970]) { out.append(Self.frame($0)) }
        return out
    }

    /// Der Moment, der zu dieser Zeit auf dem Bildschirm war (letzter davor, höchstens 10 min alt).
    func frame(at time: Date) -> (RewindFrame, String)? {
        lock.lock(); defer { lock.unlock() }
        var out: (RewindFrame, String)?
        select("""
        SELECT f.id, f.t, f.app, f.title, f.document, f.file, x.text FROM frames f JOIN frames_fts x ON x.rowid = f.id
        WHERE f.t <= ? AND f.t >= ? ORDER BY f.t DESC LIMIT 1
        """, [time.timeIntervalSince1970 + 30, time.timeIntervalSince1970 - 600]) { out = (Self.frame($0), Self.text($0, 6)) }
        return out
    }

    func events(from: Date, to: Date) -> [RewindEvent] {
        lock.lock(); defer { lock.unlock() }
        var out: [RewindEvent] = []
        select("SELECT t, kind, app, detail FROM events WHERE t >= ? AND t <= ? ORDER BY t", [from.timeIntervalSince1970, to.timeIntervalSince1970]) { st in
            out.append(RewindEvent(time: Date(timeIntervalSince1970: sqlite3_column_double(st, 0)), kind: Self.text(st, 1), app: Self.text(st, 2), detail: Self.text(st, 3)))
        }
        return out
    }

    /// Entschlüsseltes Bildschirmfoto.
    func image(_ f: RewindFrame) -> CGImage? {
        guard let sealed = try? Data(contentsOf: dir.appendingPathComponent("frames/\(f.file)")),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let data = try? AES.GCM.open(box, using: key),
              let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    // MARK: Aufräumen

    /// Löscht alles, was älter als `days` Tage ist.
    func prune(days: Int) {
        let cut = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(days - 1) * 86400)
        lock.lock()
        run("DELETE FROM frames_fts WHERE rowid IN (SELECT id FROM frames WHERE t < ?)", [cut.timeIntervalSince1970])
        run("DELETE FROM frames WHERE t < ?", [cut.timeIntervalSince1970])
        run("DELETE FROM events WHERE t < ?", [cut.timeIntervalSince1970])
        lock.unlock()
        let cutDay = Self.dayString(cut)
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("frames").path)) ?? []
        for d in folders where d < cutDay { try? FileManager.default.removeItem(at: dir.appendingPathComponent("frames/\(d)")) }
    }

    func deleteAll() {
        lock.lock()
        exec("DELETE FROM frames_fts; DELETE FROM frames; DELETE FROM events; VACUUM;")
        lock.unlock()
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("frames"))
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("frames"), withIntermediateDirectories: true)
    }

    /// Belegter Platz in Bytes und Anzahl Momente.
    func usage() -> (bytes: Int64, frames: Int) {
        var bytes: Int64 = 0
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in e { bytes += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        lock.lock(); defer { lock.unlock() }
        var n = 0
        select("SELECT count(*) FROM frames", []) { n = Int(sqlite3_column_int64($0, 0)) }
        return (bytes, n)
    }

    // MARK: SQLite

    static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }

    private static func text(_ st: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    private static func frame(_ st: OpaquePointer?) -> RewindFrame {
        RewindFrame(id: sqlite3_column_int64(st, 0), time: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)),
                    app: text(st, 2), title: text(st, 3), document: text(st, 4), file: text(st, 5))
    }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }

    private func bind(_ st: OpaquePointer?, _ args: [Any]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as Double: sqlite3_bind_double(st, n, v)
            case let v as Int64: sqlite3_bind_int64(st, n, v)
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as String: sqlite3_bind_text(st, n, v, -1, transient)
            default: sqlite3_bind_null(st, n)
            }
        }
    }

    private func run(_ sql: String, _ args: [Any]) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return }
        bind(st, args)
        sqlite3_step(st)
        sqlite3_finalize(st)
    }

    private func select(_ sql: String, _ args: [Any], row: (OpaquePointer?) -> Void) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return }
        bind(st, args)
        while sqlite3_step(st) == SQLITE_ROW { row(st) }
        sqlite3_finalize(st)
    }
}
#endif
