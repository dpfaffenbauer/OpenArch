import AppKit
import OpenArchLocalization
import Darwin
import CommonCrypto
import Security
import SQLite3

/// The full import from Arc: logins and cookies, saved passwords, autofill,
/// history, website data (local storage, IndexedDB, service workers) and the
/// installed extensions with their settings.
///
/// Arc and OpenArch are both Chromium 156, so Arc's profile files can be used
/// as they are, except for values Chromium encrypts with a key from the macOS
/// keychain. Those are decrypted with Arc's key ("Arc Safe Storage") and
/// encrypted again with OpenArch's ("OpenArch Safe Storage", SafeStorage).Chromium must not run while its profile
/// changes, so the import runs at the next launch, before Chromium starts.
enum ArcProfileImport {
    /// Arc's profiles: "Default", "Profile 1", …
    static let arcUserData = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Arc/User Data")
    static let arcBundleID = "company.thebrowser.Browser"
    /// The scheduled copies, as JSON.
    private static let pendingKey = "pendingArcProfileCopies"
    private static let resultKey = "arcProfileImportResult"

    /// One of Arc's profiles and where it goes.
    struct Copy: Codable, Equatable {
        /// Arc's profile directory, below its "User Data".
        var source: String
        /// OpenArch's, below Chromium's user data directory.
        var target: String
        /// The OpenArch profile's name, for the summary.
        var name: String
    }

    /// The copies that fill |data|'s profiles, from what ArcImporter said
    /// about them.
    static func copies(for data: LibraryData, summary: ArcImporter.Summary) -> [Copy] {
        data.profiles.compactMap { profile in
            summary.profileDirectories.first { $0.value == profile.id }
                .map { Copy(source: $0.key, target: profile.id, name: profile.name) }
        }
    }

    /// Whether Arc's profile |directory| has anything to copy.
    static func hasData(_ directory: String, in userData: URL = arcUserData) -> Bool {
        !entries(of: userData.appendingPathComponent(directory)).isEmpty
    }

    /// The summary of an import that ran at this launch, once.
    static func takeResult() -> String? {
        defer { UserDefaults.standard.removeObject(forKey: resultKey) }
        return UserDefaults.standard.string(forKey: resultKey)
    }

    /// Asks for the import at the next launch and restarts OpenArch.
    @MainActor
    static func scheduleAndRelaunch(_ copies: [Copy]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(copies), forKey: pendingKey)
        UserDefaults.standard.synchronize()
        let pid = ProcessInfo.processInfo.processIdentifier
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                              Bundle.main.bundleURL.path]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    // MARK: Running the import (before Chromium starts)

    struct Summary {
        var cookies = 0
        var passwords = 0
        var cards = 0
        var historyEntries = 0
        var extensions = 0
        var undecryptable = 0
        /// OpenArch's directories of the profiles that came over.
        var copied: Set<String> = []
        /// The profiles that did not, and why.
        var notCopied: [(name: String, reason: String)] = []

        var text: String {
            ([counts] + notCopied.map { L("Das Profil „%@“ wurde nicht kopiert: %@", $0.name, $0.reason) })
                .joined(separator: " ")
        }

        private var counts: String {
            L("%lld Cookies (Logins), %lld Passwörter, %lld Verlaufseinträge und %lld Extensions mit ihren Einstellungen.%@",
              cookies, passwords, historyEntries, extensions,
              undecryptable > 0 ? L(" %lld Werte ließen sich nicht entschlüsseln und wurden ausgelassen.", undecryptable) : "")
        }
    }

    enum ImportError: LocalizedError {
        case noKeychainAccess(String, OSStatus)
        case copyFailed(String)
        case noData

        var errorDescription: String? {
            switch self {
            case .noKeychainAccess(let service, let status):
                L("Der Schlüssel „%@“ konnte nicht aus dem Schlüsselbund gelesen werden (%@). Ohne ihn lassen sich Logins und Passwörter nicht übernehmen.", service, String(status))
            case .copyFailed(let detail):
                L("Das Arc-Profil konnte nicht kopiert werden: %@", detail)
            case .noData:
                L("Arc hat auf diesem Mac keine Daten dafür.")
            }
        }
    }

    /// Profile entries that are caches, or that would make Chromium restore
    /// Arc's own windows.
    private static let skipped: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "DawnWebGPUCache", "DawnGraphiteCache", "GrShaderCache", "ShaderCache",
        "Sessions", "Sessions_Encrypted", "Current Session", "Current Tabs", "Last Session", "Last Tabs",
        "WebRTC Logs", "GCM Store", "LOCK", "LOG", "LOG.old", "SingletonLock", "SingletonCookie", "SingletonSocket",
    ]

    /// Runs a scheduled import into |chromiumData|'s profiles. Call before
    /// Chromium starts.
    static func runIfPending(chromiumData: URL, history: (URL) -> Int) {
        guard let scheduled = UserDefaults.standard.data(forKey: pendingKey) else { return }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        let message: String
        do {
            let copies = try JSONDecoder().decode([Copy].self, from: scheduled)
            let summary = try run(copies, into: chromiumData, history: history)
            message = L("Aus Arc übernommen: %@", summary.text)
        } catch {
            message = L("Der vollständige Import ist fehlgeschlagen. %@", error.localizedDescription)
        }
        UserDefaults.standard.set(message, forKey: resultKey)
    }

    /// Copies each profile into |chromiumData|; one that cannot be copied is
    /// named in the summary and does not stop the others. |userData| and
    /// |key|: Arc's profiles and their key (the self-test brings its own).
    /// |progress| hears what is being done, 0–1.
    static func run(_ copies: [Copy], into chromiumData: URL, from userData: URL = arcUserData, key: Data? = nil,
                    progress: (@Sendable (Double, String) -> Void)? = nil, history: (URL) -> Int) throws -> Summary {
        progress?(0.05, L("Schlüssel von Arc"))
        // Read once: macOS may ask each time.
        let arcKey = try key ?? keychainKey(service: "Arc Safe Storage")
        var summary = Summary()
        for (index, copy) in copies.enumerated() {
            do {
                guard hasData(copy.source, in: userData) else { throw ImportError.noData }
                try run(into: chromiumData.appendingPathComponent(copy.target),
                        from: userData.appendingPathComponent(copy.source), arcKey: arcKey, summary: &summary,
                        progress: { value, label in
                            progress?(0.1 + 0.9 * (Double(index) + value) / Double(copies.count), label)
                        }, history: history)
                summary.copied.insert(copy.target)
            } catch {
                summary.notCopied.append((copy.name, error.localizedDescription))
            }
        }
        return summary
    }

    private static func run(into target: URL, from source: URL, arcKey: Data, summary: inout Summary,
                            progress: (Double, String) -> Void, history: (URL) -> Int) throws {
        // The login keychain's key, or the mock key where this launch still
        // uses it (SafeStorage.prepare runs first).
        let openArchKey = SafeStorage.key
        let fm = FileManager.default

        // Keep what OpenArch had, just in case.
        var backup: URL?
        if fm.fileExists(atPath: target.path) {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let folder = target.deletingLastPathComponent()
                .appendingPathComponent("\(target.lastPathComponent) (vor Arc-Import \(formatter.string(from: Date())))")
            try fm.moveItem(at: target, to: folder)
            backup = folder
        }
        progress(0.05, "Profil kopieren")
        do {
            try cloneProfile(into: target, from: source)
        } catch {
            // Not half a profile: what was there before comes back.
            try? fm.removeItem(at: target)
            if let backup { try? fm.moveItem(at: backup, to: target) }
            throw error
        }

        let reencrypt: [(file: String, table: String, column: String, count: WritableKeyPath<Summary, Int>)] = [
            ("Cookies", "cookies", "encrypted_value", \.cookies),
            ("Login Data", "logins", "password_value", \.passwords),
            ("Login Data For Account", "logins", "password_value", \.passwords),
            ("Web Data", "credit_cards", "card_number_encrypted", \.cards),
        ]
        for (index, entry) in reencrypt.enumerated() {
            progress(0.3 + 0.5 * Double(index) / Double(reencrypt.count),
                      entry.table == "cookies" ? L("Logins") : entry.table == "logins" ? L("Passwörter") : L("Formulardaten"))
            let url = target.appendingPathComponent(entry.file)
            guard fm.fileExists(atPath: url.path) else { continue }
            let (converted, failed) = reencryptColumn(database: url, table: entry.table, column: entry.column,
                                                      from: arcKey, to: openArchKey)
            summary[keyPath: entry.count] += converted
            summary.undecryptable += failed
        }
        progress(0.85, "Verlauf")
        summary.historyEntries += history(target.appendingPathComponent("History"))
        summary.extensions += ((try? fm.contentsOfDirectory(atPath: target.appendingPathComponent("Extensions").path)) ?? [])
            .filter { $0.count == 32 }.count
    }

    /// What there is to copy in a profile.
    private static func entries(of profile: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: profile.path)) ?? [])
            .filter { !skipped.contains($0) && !$0.hasPrefix(".") }
    }

    /// Copies Arc's profile without caches and session files. APFS clones:
    /// instant, and no extra space until files change.
    static func cloneProfile(into target: URL, from profile: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for name in entries(of: profile) {
            let source = profile.appendingPathComponent(name).path
            let destination = target.appendingPathComponent(name).path
            // Clone file by file (copy-on-write); copies only where APFS
            // cannot clone.
            let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)
            guard copyfile(source, destination, nil, flags) == 0 else {
                throw ImportError.copyFailed("\(name): \(String(cString: strerror(errno)))")
            }
        }
    }

    // MARK: Chromium's encryption (OSCrypt on macOS)

    /// The keychain password Chromium uses for |service|; macOS asks the
    /// user once whether OpenArch may read it.
    static func keychainKey(service: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let password = result as? Data else {
            throw ImportError.noKeychainAccess(service, status)
        }
        return derivedKey(password: password)
    }

    /// PBKDF2-SHA1 with Chromium's fixed salt and iteration count.
    static func derivedKey(password: Data) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        _ = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        return key
    }

    /// AES-128-CBC with PKCS#7 padding and an IV of 16 spaces.
    static func aes(_ operation: CCOperation, _ data: Data, key: Data) -> Data? {
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var output = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let outputCount = output.count
        let status = output.withUnsafeMutableBytes { outputBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                dataBytes.baseAddress, data.count, outputBytes.baseAddress, outputCount, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(written)
    }

    /// Re-encrypts Chromium's "v10" values in one column. Returns how many
    /// values were converted and how many could not be decrypted (those are
    /// cleared, so Chromium does not choke on them).
    static func reencryptColumn(database: URL, table: String, column: String, from oldKey: Data, to newKey: Data) -> (Int, Int) {
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK else { return (0, 0) }
        defer { sqlite3_close(db) }
        var select: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT rowid, \(column) FROM \(table)", -1, &select, nil) == SQLITE_OK else {
            return (0, 0)
        }
        var updates: [(Int64, Data)] = []
        var failed = 0
        let prefix = Data("v10".utf8)
        while sqlite3_step(select) == SQLITE_ROW {
            let rowid = sqlite3_column_int64(select, 0)
            guard let bytes = sqlite3_column_blob(select, 1) else { continue }
            let value = Data(bytes: bytes, count: Int(sqlite3_column_bytes(select, 1)))
            guard value.starts(with: prefix) else { continue }
            if let plain = aes(CCOperation(kCCDecrypt), value.dropFirst(3), key: oldKey),
               let encrypted = aes(CCOperation(kCCEncrypt), plain, key: newKey) {
                updates.append((rowid, prefix + encrypted))
            } else {
                updates.append((rowid, Data()))
                failed += 1
            }
        }
        sqlite3_finalize(select)

        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        var update: OpaquePointer?
        sqlite3_prepare_v2(db, "UPDATE \(table) SET \(column) = ?1 WHERE rowid = ?2", -1, &update, nil)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (rowid, data) in updates {
            _ = data.withUnsafeBytes { sqlite3_bind_blob(update, 1, $0.baseAddress, Int32(data.count), transient) }
            sqlite3_bind_int64(update, 2, rowid)
            sqlite3_step(update)
            sqlite3_reset(update)
        }
        sqlite3_finalize(update)
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        return (updates.count - failed, failed)
    }
}
