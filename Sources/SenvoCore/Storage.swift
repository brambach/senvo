import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

enum MailStoreError: Error, LocalizedError, Equatable {
    case database(Int32), unsupportedSchema, invalidRecord, staleSnapshot

    var errorDescription: String? {
        switch self {
        case .database(let code): return "The local mail database is unavailable (SQLite \(code))."
        case .unsupportedSchema: return "This mailbox was saved by a newer version of Senvo."
        case .invalidRecord: return "Local mail has an invalid or conflicting account identity."
        case .staleSnapshot: return "Another session changed local mail. Reload before saving."
        }
    }
}

/// One SQLite database per app container. The lock protects both the SQLite
/// connection and its in-memory comparison snapshot. Callers serialize saves
/// in UI edit order, and must load an existing database before replacing it.
final class MailStore: @unchecked Sendable {
    private enum Table: String, CaseIterable { case accounts, threads, drafts }

    private let db: OpaquePointer
    private let lock = NSLock()
    private var last: MailState?
    private var revision: Int64 = 0
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        guard url.isFileURL else { throw MailStoreError.invalidRecord }
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            sqlite3_close_v2(connection)
            throw MailStoreError.database(status)
        }
        db = connection
        // All stored fields are initialized. A throwing init now calls deinit.
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #if os(iOS)
        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                ofItemAtPath: url.path)
        #endif
        try ok(sqlite3_busy_timeout(db, 2_500))
        try execute("PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON; PRAGMA trusted_schema=OFF;")
        try execute("PRAGMA synchronous=FULL; PRAGMA cache_size=-1024; PRAGMA temp_store=MEMORY;")
        try transaction(write: true) {
            switch try scalar("PRAGMA user_version") {
            case 0:
                try execute("CREATE TABLE snapshot (revision INTEGER NOT NULL); INSERT INTO snapshot VALUES(0);")
                for table in Table.allCases {
                    let rule = table == .accounts
                        ? "CHECK(owner=id)"
                        : "REFERENCES accounts(id) ON DELETE CASCADE"
                    try execute("""
                        CREATE TABLE \(table.rawValue) (
                          id TEXT PRIMARY KEY NOT NULL,
                          owner TEXT NOT NULL \(rule),
                          position INTEGER NOT NULL,
                          payload BLOB NOT NULL
                        ) WITHOUT ROWID;
                        """)
                    if table != .accounts {
                        try execute("CREATE INDEX \(table.rawValue)_owner ON \(table.rawValue)(owner);")
                    }
                }
                try execute("PRAGMA user_version=1")
            case 1: break
            default: throw MailStoreError.unsupportedSchema
            }
        }
    }

    deinit { sqlite3_close_v2(db) }

    func load() throws -> MailState {
        lock.lock()
        defer { lock.unlock() }
        let (state, generation) = try transaction(write: false) {
            let generation = try scalar("SELECT revision FROM snapshot")
            let accounts: [MailAccount] = try read(.accounts, owner: { $0.id })
            let threads: [MailThread] = try read(.threads, owner: { $0.account })
            let drafts: [MailDraft] = try read(.drafts, owner: { $0.account })
            let result = MailState(accounts: accounts, threads: threads, drafts: drafts)
            try validate(result)
            return (result, generation)
        }
        revision = generation
        last = state
        return state
    }

    func save(_ state: MailState) throws {
        lock.lock()
        defer { lock.unlock() }
        if last == state {
            guard try scalar("SELECT revision FROM snapshot") == revision else {
                throw MailStoreError.staleSnapshot
            }
            return
        }
        try validate(state)
        try transaction(write: true) {
            guard try scalar("SELECT revision FROM snapshot") == revision else {
                throw MailStoreError.staleSnapshot
            }
            try update(.accounts, last?.accounts ?? [], state.accounts, owner: { $0.id })
            try update(.threads, last?.threads ?? [], state.threads, owner: { $0.account })
            try update(.drafts, last?.drafts ?? [], state.drafts, owner: { $0.account })
            try execute("UPDATE snapshot SET revision=revision+1")
        }
        revision += 1
        last = state
    }

    private func validate(_ state: MailState) throws {
        let accountIDs = Set(state.accounts.map(\.id))
        guard accountIDs.count == state.accounts.count,
              state.threads.allSatisfy({ accountIDs.contains($0.account) }),
              state.drafts.allSatisfy({ accountIDs.contains($0.account) }) else {
            throw MailStoreError.invalidRecord
        }
    }

    private func read<T: Decodable & Identifiable>(_ table: Table, owner: (T) -> String) throws -> [T]
    where T.ID == String {
        let decoder = JSONDecoder()
        let query = "SELECT id,owner,payload FROM \(table.rawValue) ORDER BY position"
        let select = try prepare(query)
        defer { sqlite3_finalize(select) }
        var records = [T]()
        var ids = Set<String>()
        while true {
            let code = sqlite3_step(select)
            if code == SQLITE_DONE { return records }
            guard code == SQLITE_ROW else { throw MailStoreError.database(code) }
            guard let id = sqlite3_column_text(select, 0),
                  let account = sqlite3_column_text(select, 1),
                  let bytes = sqlite3_column_blob(select, 2) else {
                throw MailStoreError.invalidRecord
            }
            let count = Int(sqlite3_column_bytes(select, 2))
            let payload = Data(bytes: bytes, count: count)
            let record = try decoder.decode(T.self, from: payload)
            // SQLite's binary key comparison can distinguish canonically
            // equivalent strings that a Swift Dictionary treats as one key.
            guard !record.id.isEmpty, !record.id.utf8.contains(0), ids.insert(record.id).inserted,
                  record.id.utf8.count == sqlite3_column_bytes(select, 0),
                  owner(record).utf8.count == sqlite3_column_bytes(select, 1),
                  record.id.utf8.elementsEqual(String(cString: id).utf8),
                  owner(record).utf8.elementsEqual(String(cString: account).utf8) else {
                throw MailStoreError.invalidRecord
            }
            records.append(record)
        }
    }

    /// Encode only new or modified records. Reordering rows never re-encodes
    /// messages or draft attachments. The old snapshot uses Swift copy-on-write.
    private func update<T: Encodable & Equatable & Identifiable>(
        _ table: Table, _ old: [T], _ new: [T], owner: (T) -> String
    ) throws where T.ID == String {
        if old == new { return }
        // A star, read flag or draft edit normally changes a single row.
        // Avoid materializing a full lookup table when IDs stay in order.
        var edits: [Int]? = old.count == new.count ? [] : nil
        if edits != nil {
            for i in old.indices where old[i] != new[i] {
                guard old[i].id == new[i].id else {
                    edits = nil
                    break
                }
                guard owner(old[i]) == owner(new[i]) else { throw MailStoreError.invalidRecord }
                edits?.append(i)
            }
        }
        let previous: [String: (Int, T)] = edits == nil
            ? Dictionary(uniqueKeysWithValues: old.enumerated().map { ($1.id, ($0, $1)) })
            : [:]
        let name = table.rawValue
        let remove = try prepare("DELETE FROM \(name) WHERE id=?")
        defer { sqlite3_finalize(remove) }
        let move = try prepare("UPDATE \(name) SET position=?2 WHERE id=?1")
        defer { sqlite3_finalize(move) }
        let upsert = try prepare("""
            INSERT INTO \(name)(id,position,owner,payload) VALUES (?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET position=excluded.position, payload=excluded.payload
            WHERE owner=excluded.owner
            """)
        defer { sqlite3_finalize(upsert) }
        if edits == nil {
            let ids = Set(new.map(\.id))
            guard ids.count == new.count else { throw MailStoreError.invalidRecord }
            for value in old where !ids.contains(value.id) {
                try bind(value.id, remove, 1)
                try run(remove)
            }
        }
        let encoder = JSONEncoder()
        for i in edits ?? Array(new.indices) {
            let record = new[i]
            if let (index, value) = previous[record.id] {
                guard owner(value) == owner(record) else { throw MailStoreError.invalidRecord }
                if value == record {
                    if index != i {
                        try bind(record.id, move, 1)
                        try ok(sqlite3_bind_int64(move, 2, Int64(i)))
                        try run(move)
                    }
                    continue
                }
            }
            let data = try encoder.encode(record)
            guard data.count <= Int(Int32.max) else { throw MailStoreError.invalidRecord }
            try bind(record.id, upsert, 1)
            try ok(sqlite3_bind_int64(upsert, 2, Int64(i)))
            try bind(owner(record), upsert, 3)
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                try ok(sqlite3_bind_blob(upsert, 4, buffer.baseAddress, Int32(buffer.count), transient))
            }
            try run(upsert)
            guard sqlite3_changes(db) == 1 else { throw MailStoreError.invalidRecord }
        }
    }

    private func transaction<T>(write: Bool, _ body: () throws -> T) throws -> T {
        try execute(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func ok(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw MailStoreError.database(code) }
    }

    private func execute(_ sql: String) throws {
        try ok(sqlite3_exec(db, sql, nil, nil, nil))
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try ok(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw MailStoreError.database(SQLITE_ERROR) }
        return statement
    }

    private func scalar(_ sql: String) throws -> Int64 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_ROW else { throw MailStoreError.database(code) }
        return sqlite3_column_int64(statement, 0)
    }

    private func bind(_ value: String, _ statement: OpaquePointer, _ slot: Int32) throws {
        guard !value.isEmpty, !value.utf8.contains(0) else { throw MailStoreError.invalidRecord }
        try ok(sqlite3_bind_text(statement, slot, value, -1, transient))
    }

    private func run(_ statement: OpaquePointer) throws {
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else { throw MailStoreError.database(code) }
        try ok(sqlite3_reset(statement))
        try ok(sqlite3_clear_bindings(statement))
    }
}
