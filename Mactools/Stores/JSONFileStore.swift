import Foundation

enum AppDataDirectory {
    // Keep the original data as a backup when upgrading to the renamed app.
    private static let legacyName = "Wetools"
    private static let migrationLock = NSLock()

    static func url(in applicationSupport: URL? = nil) throws -> URL {
        let fileManager = FileManager.default
        let base = try applicationSupport ?? fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let destination = base.appendingPathComponent("Mactools", isDirectory: true)
        migrationLock.lock()
        defer { migrationLock.unlock() }
        if fileManager.fileExists(atPath: destination.path) { return destination }

        let legacy = base.appendingPathComponent(legacyName, isDirectory: true)
        if fileManager.fileExists(atPath: legacy.path) {
            let staging = base.appendingPathComponent(".Mactools-migration-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.copyItem(at: legacy, to: staging)
                try fileManager.moveItem(at: staging, to: destination)
            } catch {
                try? fileManager.removeItem(at: staging)
                throw error
            }
        } else {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        return destination
    }

    static func clipboardImagePath(_ path: String, in applicationSupport: URL? = nil) throws -> String {
        let destination = try url(in: applicationSupport)
        let source = URL(fileURLWithPath: path).standardizedFileURL
        let legacyImages = destination.deletingLastPathComponent()
            .appendingPathComponent(legacyName, isDirectory: true)
            .appendingPathComponent("ClipboardImages", isDirectory: true).standardizedFileURL
        guard source.deletingLastPathComponent() == legacyImages else { return path }
        let migrated = destination.appendingPathComponent("ClipboardImages", isDirectory: true)
            .appendingPathComponent(source.lastPathComponent)
        return FileManager.default.fileExists(atPath: migrated.path) ? migrated.path : path
    }
}

final class JSONFileStore<Value: Codable> {
    private let fileName: String
    private let applicationSupportDirectory: URL?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileName: String, applicationSupportDirectory: URL? = nil) {
        self.fileName = fileName
        self.applicationSupportDirectory = applicationSupportDirectory
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        decoder = JSONDecoder()
    }

    func load() -> Value? {
        do {
            let url = try fileURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return try decoder.decode(Value.self, from: data)
        } catch {
            NSLog("Failed to load \(fileName): \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult
    func save(_ value: Value) -> Bool {
        do {
            let url = try fileURL()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            NSLog("Failed to save \(fileName): \(error.localizedDescription)")
            return false
        }
    }

    private func fileURL() throws -> URL {
        try AppDataDirectory.url(in: applicationSupportDirectory).appendingPathComponent(fileName)
    }
}
