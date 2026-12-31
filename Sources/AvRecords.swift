import Foundation
import CryptoKit
import Security

// Keep browser records outside shared Documents. One device-only key protects
// URL-bearing metadata, including query parameters required to resume downloads.
enum AvRecords {
    static let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BrowserRecords", isDirectory: true)
        prepare(url)
        return url
    }()

    private static func prepare(_ url: URL) {
        var folder = url
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? folder.setResourceValues(flags)
    }

    static let previews: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AvPrivatePreviews", isDirectory: true)
        prepare(url)
        return url
    }()

    static func removeStalePreviews() {
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(at: previews, includingPropertiesForKeys: nil)) ?? [] {
            if UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
                try? fm.removeItem(at: file)
            }
        }
    }

    private static func key() throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.desktopbrowser.records",
            kSecAttrAccount as String: "v1"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound else { throw CocoaError(.fileReadNoPermission) }
        let value = SymmetricKey(size: .bits256)
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        entry[kSecValueData as String] = value.withUnsafeBytes { Data($0) }
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        return value
    }

    private static let queue = DispatchQueue(label: "av.records", qos: .utility)
    private static var unreadable = Set<String>()
    private static var cachedKey: SymmetricKey?
    private static func currentKey() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        let value = try key()
        cachedKey = value
        return value
    }

    // The three browser lists use the original preferences workflow.
    // Keep ciphertext separate from older JSON preferences.
    private static let lists: Set<String> = ["av_fav_v2", "av_hist_v2", "av_read_v2"]
    private static func preference(_ name: String) -> String { "av.sealed." + name }

    static func read(_ name: String) -> Data? {
        queue.sync {
            if lists.contains(name) {
                let defaults = UserDefaults.standard
                let slot = preference(name)
                if defaults.object(forKey: slot) != nil {
                    do {
                        guard let bytes = defaults.data(forKey: slot) else { throw CocoaError(.fileReadCorruptFile) }
                        let box = try AES.GCM.SealedBox(combined: bytes)
                        let data = try AES.GCM.open(box, using: currentKey(), authenticating: Data(name.utf8))
                        unreadable.remove(name)
                        return data
                    } catch {
                        unreadable.insert(name)
                        NSLog("Avenger could not open saved preferences")
                        return nil
                    }
                }
            }
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                let old = UserDefaults.standard.data(forKey: name)
                if let old { persist(old, name) }
                return old
            }
            do {
                let bytes = try Data(contentsOf: url)
                let box = try AES.GCM.SealedBox(combined: bytes)
                let data = try AES.GCM.open(box, using: currentKey(), authenticating: Data(name.utf8))
                if lists.contains(name) {
                    UserDefaults.standard.set(bytes, forKey: preference(name))
                }
                unreadable.remove(name)
                return data
            } catch {
                // Never replace an inaccessible archive with an empty one.
                unreadable.insert(name)
                NSLog("Avenger could not read browser records")
                return nil
            }
        }
    }

    private static func persist(_ data: Data, _ name: String) {
        guard !unreadable.contains(name) else { return }
        do {
            let box = try AES.GCM.seal(data, using: currentKey(), authenticating: Data(name.utf8))
            guard let bytes = box.combined else { return }
            let url = directory.appendingPathComponent(name)
            // Keep an existing file current for rollback, including history clears.
            if !lists.contains(name) || FileManager.default.fileExists(atPath: url.path) {
                try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            if lists.contains(name) {
                UserDefaults.standard.set(bytes, forKey: preference(name))
            }
            UserDefaults.standard.removeObject(forKey: name)
        } catch { NSLog("Avenger could not save browser records") }
    }

    static func write(_ data: Data, _ name: String) {
        if lists.contains(name) {
            queue.sync { persist(data, name) }
        } else {
            queue.async { persist(data, name) }
        }
    }

    static func flush() { queue.sync {} }

    static func clear(_ name: String) {
        queue.sync {
            unreadable.remove(name)
            if lists.contains(name) { UserDefaults.standard.removeObject(forKey: preference(name)) }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            UserDefaults.standard.removeObject(forKey: name)
        }
    }
}
