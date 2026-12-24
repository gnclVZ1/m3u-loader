import CryptoKit
import Foundation
import Security

/// Keeps the app's files encrypted, because playlists and logins hold passwords.
enum Vault {
    /// The iPhone would not give the key yet. The files are fine, so nothing may be written over them.
    struct Locked: Error { let status: OSStatus }

    static var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("M3U Loader", isDirectory: true)
    private static let lock = NSLock()
    private static var known: SymmetricKey?

    static func read<T: Decodable>(_ type: T.Type, from name: String) throws -> T? {
        let file = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let sealed = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        return try JSONDecoder().decode(type, from: AES.GCM.open(sealed, using: key(create: false)))
    }

    static func write<T: Encodable>(_ value: T, to name: String) throws {
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(value), using: key(create: true)).combined else { return }
        try makeFolder()
        try sealed.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// Puts a file that cannot be read out of the way, without deleting it.
    static func setAside(_ name: String) {
        let old = folder.appendingPathComponent(name + ".unreadable")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: folder.appendingPathComponent(name), to: old)
    }

    private static func makeFolder() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }

    // MARK: The key

    private static func key(create: Bool) throws -> SymmetricKey {
        lock.lock(); defer { lock.unlock() }
        if let known { return known }
        if let data = try storedKey(), data.count == 32 { known = SymmetricKey(data: data); return known! }
        guard create else { throw CocoaError(.fileReadCorruptFile) }
        let fresh = SymmetricKey(size: .bits256)
        try store(key: fresh.withUnsafeBytes { Data($0) })
        known = fresh
        return fresh
    }

    #if os(macOS)
    // In a file that only this user can read and that backups leave out. The keychain would ask for the Mac's
    // password after every update, as this app is not signed with a certificate from Apple.
    private static var keyFile: URL { folder.appendingPathComponent("key") }

    private static func storedKey() throws -> Data? { FileManager.default.fileExists(atPath: keyFile.path) ? try Data(contentsOf: keyFile) : nil }

    private static func store(key: Data) throws {
        try makeFolder()
        guard FileManager.default.createFile(atPath: keyFile.path, contents: key, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteNoPermission) }
        var file = keyFile, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }
    #else
    private static let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.m3uloader", kSecAttrAccount: "library"]

    private static func storedKey() throws -> Data? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &found)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Locked(status: status) }
        return found as? Data
    }

    private static func store(key: Data) throws {
        let status = SecItemAdd(item.merging([kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { a, _ in a } as CFDictionary, nil)
        guard status == errSecSuccess else { throw Locked(status: status) }
    }
    #endif
}
