import Foundation
import XCTest
@testable import AppStorageCore

final class AppDataDirectoryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MactoolsStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testFreshInstallWritesOnlyToCurrentDirectory() throws {
        let store = JSONFileStore<[String: String]>(fileName: "settings.json", applicationSupportDirectory: root)
        XCTAssertTrue(store.save(["language": "en"]))
        XCTAssertEqual(store.load(), ["language": "en"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Mactools/settings.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Wetools").path))
    }

    func testLegacySettingsAndImagesAreCopiedWithoutRemovingBackup() throws {
        let legacy = root.appendingPathComponent("Wetools", isDirectory: true)
        let image = legacy.appendingPathComponent("ClipboardImages/entry.png")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        let imageData = Data([1, 2, 3, 4])
        try imageData.write(to: image)
        let settings = try JSONEncoder().encode(["language": "zh-Hans", "hotkey": "custom"])
        try settings.write(to: legacy.appendingPathComponent("settings.json"))
        let history = Data("existing clipboard history".utf8)
        try history.write(to: legacy.appendingPathComponent("clipboard-history.json"))

        let store = JSONFileStore<[String: String]>(fileName: "settings.json", applicationSupportDirectory: root)
        XCTAssertEqual(store.load(), ["language": "zh-Hans", "hotkey": "custom"])
        let current = try AppDataDirectory.url(in: root)
        XCTAssertEqual(try Data(contentsOf: current.appendingPathComponent("ClipboardImages/entry.png")), imageData)
        XCTAssertEqual(try Data(contentsOf: current.appendingPathComponent("clipboard-history.json")), history)
        XCTAssertEqual(try Data(contentsOf: image), imageData)
        XCTAssertEqual(try Data(contentsOf: legacy.appendingPathComponent("settings.json")), settings)
        XCTAssertEqual(
            try AppDataDirectory.clipboardImagePath(image.path, in: root),
            current.appendingPathComponent("ClipboardImages/entry.png").path
        )
    }

    func testExistingCurrentDataIsNeverOverwrittenByMigration() throws {
        let legacy = root.appendingPathComponent("Wetools", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try JSONEncoder().encode(["language": "old"]).write(to: legacy.appendingPathComponent("settings.json"))
        let current = root.appendingPathComponent("Mactools", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        try JSONEncoder().encode(["language": "new"]).write(to: current.appendingPathComponent("settings.json"))

        let store = JSONFileStore<[String: String]>(fileName: "settings.json", applicationSupportDirectory: root)
        XCTAssertEqual(store.load(), ["language": "new"])
        XCTAssertEqual(try AppDataDirectory.url(in: root), current)
        XCTAssertEqual(try AppDataDirectory.url(in: root), current)
    }

    func testUnrelatedAndMissingImagesKeepTheirOriginalPaths() throws {
        let unrelated = root.appendingPathComponent("OtherApp/entry.png").path
        let missing = root.appendingPathComponent("Wetools/ClipboardImages/missing.png").path
        XCTAssertEqual(try AppDataDirectory.clipboardImagePath(unrelated, in: root), unrelated)
        XCTAssertEqual(try AppDataDirectory.clipboardImagePath(missing, in: root), missing)
    }
}
