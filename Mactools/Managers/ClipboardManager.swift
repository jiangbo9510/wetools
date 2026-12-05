import AppKit
import ApplicationServices
import Carbon
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ClipboardManager: ObservableObject {
    @Published private(set) var items: [ClipboardItem] = [] {
        didSet { itemsRevision &+= 1 }
    }
    private(set) var itemsRevision = 0

    private let settings: AppSettings
    private let store = JSONFileStore<ClipboardHistorySnapshot>(fileName: "clipboard-history.json")
    private let storageQueue = DispatchQueue(label: "Mactools.Clipboard.Storage", qos: .utility)
    private let pasteboardQueue = DispatchQueue(label: "Mactools.Clipboard.Read", qos: .userInitiated)
    private var pendingReadVersion: Int?
    private var timer: Timer?
    private var pasteTask: Task<Void, Never>?
    private var historyGeneration = 0
    private var lastChangeCount = NSPasteboard.general.changeCount

    init(settings: AppSettings) {
        self.settings = settings
        let savedItems = store.load()?.items ?? []
        items = savedItems.map { item in
            guard let path = item.imagePath else { return item }
            var migratedItem = item
            migratedItem.imagePath = (try? AppDataDirectory.clipboardImagePath(path)) ?? path
            return migratedItem
        }
        if items != savedItems { persist() }
    }

    func startMonitoring() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.refreshPasteboard()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        pasteTask?.cancel()
    }

    func flushPendingStorage() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let queue = storageQueue
            pasteboardQueue.async {
                DispatchQueue.main.async {
                    queue.async {
                        // Include captures published after a background pasteboard read.
                        DispatchQueue.main.async {
                            queue.async { continuation.resume() }
                        }
                    }
                }
            }
        }
    }

    func delete(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        persist(removing: [item])
    }

    func clear() {
        historyGeneration += 1
        lastChangeCount = NSPasteboard.general.changeCount
        pendingReadVersion = nil
        let removed = items
        items.removeAll()
        persist(removing: removed)
    }

    private func writeToPasteboard(_ item: ClipboardItem) -> Bool {
        let object: NSPasteboardWriting
        switch item.kind {
        case .text:
            guard let text = item.text else { return false }
            object = text as NSString
        case .image:
            guard let imagePath = item.imagePath,
                  let image = NSImage(contentsOfFile: imagePath) else { return false }
            object = image
        case .file:
            guard let filePath = item.filePath else { return false }
            object = URL(fileURLWithPath: filePath) as NSURL
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let didWrite = pasteboard.writeObjects([object])
        lastChangeCount = pasteboard.changeCount
        return didWrite
    }

    func paste(_ item: ClipboardItem, autoPaste: Bool) {
        paste(item, autoPaste: autoPaste, targetApplication: nil)
    }

    func paste(_ item: ClipboardItem, autoPaste: Bool, targetApplication: NSRunningApplication?) {
        pasteTask?.cancel()
        guard writeToPasteboard(item) else { return }
        promoteToMostRecent(item)
        guard autoPaste else { return }
        guard ensureAccessibilityPermissionForAutoPaste() else { return }
        let pasteboardVersion = lastChangeCount

        pasteTask = Task { @MainActor [weak self] in
            if let targetApplication, !targetApplication.isActive {
                targetApplication.activate(options: [.activateIgnoringOtherApps])
                for _ in 0..<16 {
                    if targetApplication.isActive { break }
                    do {
                        try await Task.sleep(nanoseconds: 25_000_000)
                    } catch {
                        return
                    }
                }
                guard targetApplication.isActive else { return }
            }
            guard !Task.isCancelled, NSPasteboard.general.changeCount == pasteboardVersion else { return }
            self?.simulateCommandV(targetApplication: targetApplication)
        }
    }

    private func ensureAccessibilityPermissionForAutoPaste() -> Bool {
        if AXIsProcessTrusted() {
            return true
        }

        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        NSLog("Accessibility permission is required to paste clipboard history into the previous app.")
        return false
    }

    func refreshPasteboard() {
        let version = NSPasteboard.general.changeCount
        guard version != lastChangeCount, version != pendingReadVersion else { return }
        pendingReadVersion = version
        let generation = historyGeneration
        // Promised clipboard data can invoke another application's provider.
        // Never wait for that process on the shortcut or drawing thread.
        pasteboardQueue.async { [weak self] in
            let pasteboard = NSPasteboard.general
            let payload = pasteboard.changeCount == version ? Self.readPayload(from: pasteboard) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.pendingReadVersion == version { self.pendingReadVersion = nil }
                guard self.historyGeneration == generation,
                      self.lastChangeCount != version,
                      NSPasteboard.general.changeCount == version else { return }
                self.lastChangeCount = version
                if let payload { self.enqueue(payload) }
            }
        }
    }

    private nonisolated static func readPayload(from pasteboard: NSPasteboard) -> Payload? {
        if let file = readFileURL(from: pasteboard) { return .file(file) }
        if let text = pasteboard.string(forType: .string), !text.isEmpty { return .text(text) }
        return readImageData(from: pasteboard).map(Payload.image)
    }

    private enum Payload: Sendable {
        case text(String)
        case file(URL)
        case image(Data)
    }

    private func enqueue(_ payload: Payload) {
        let generation = historyGeneration
        let timestamp = Date()
        storageQueue.async { [self] in
            guard let item = Self.makeItem(payload, timestamp: timestamp) else { return }
            DispatchQueue.main.async {
                guard generation == self.historyGeneration, self.items.first?.contentHash != item.contentHash else {
                    self.removeImageFiles([item.imagePath].compactMap { $0 })
                    return
                }
                let limit = max(1, self.settings.maxClipboardHistory)
                let previous = self.items
                let next = [item] + previous.filter { $0.contentHash != item.contentHash }.prefix(limit - 1)
                self.items = next
                let retained = Set(next.map(\.id))
                self.persist(removing: previous.filter { !retained.contains($0.id) })
            }
        }
    }

    private nonisolated static func makeItem(_ payload: Payload, timestamp: Date) -> ClipboardItem? {
        var item = ClipboardItem(id: UUID(), kind: .text, preview: "", text: nil, imagePath: nil,
                                 filePath: nil, fileType: nil, contentHash: "", createdAt: timestamp)
        switch payload {
        case .text(let text):
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { return nil }
            item.text = text
            item.preview = normalized.previewText
            item.contentHash = sha256(Data(normalized.utf8))
        case .file(let url):
            guard !url.path.isEmpty else { return nil }
            item.kind = .file
            item.preview = url.lastPathComponent
            item.filePath = url.path
            item.fileType = url.pathExtension.lowercased()
            item.contentHash = sha256(Data(url.path.utf8))
        case .image(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            let png = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(encoder, image, nil)
            guard CGImageDestinationFinalize(encoder) else { return nil }
            do {
                let url = try imageDirectory().appendingPathComponent("\(item.id.uuidString).png")
                try png.write(to: url, options: .atomic)
                item.kind = .image
                item.preview = "Image"
                item.imagePath = url.path
                item.contentHash = sha256(png as Data)
            } catch {
                NSLog("Failed to store clipboard image: %@", error.localizedDescription)
                return nil
            }
        }
        return item
    }

    private nonisolated static func readImageData(from pasteboard: NSPasteboard) -> Data? {
        let types = [NSPasteboard.PasteboardType.png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier)]
        for type in types {
            if let data = pasteboard.data(forType: type) { return data }
        }
        return (pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage)?.tiffRepresentation
    }


    private nonisolated static func readFileURL(from pasteboard: NSPasteboard) -> URL? {
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: nil),
           let url = objects.compactMap({ $0 as? URL }).first,
           url.isFileURL {
            return url
        }

        if let string = pasteboard.string(forType: .fileURL),
           let url = URL(string: string),
           url.isFileURL {
            return url
        }

        return nil
    }

    private func promoteToMostRecent(_ item: ClipboardItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var next = items
        var promotedItem = next.remove(at: index)
        promotedItem.createdAt = Date()
        next.insert(promotedItem, at: 0)
        items = next
        persist()
    }

    private func persist(removing removed: [ClipboardItem] = []) {
        let snapshot = ClipboardHistorySnapshot(items: items)
        let activePaths = Set(items.compactMap(\.imagePath))
        let removedPaths = removed.compactMap(\.imagePath).filter { !activePaths.contains($0) }
        let store = self.store
        storageQueue.async {
            if store.save(snapshot) {
                Self.deleteFiles(removedPaths)
            }
        }
    }

    private func removeImageFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        storageQueue.async { Self.deleteFiles(paths) }
    }

    private nonisolated static func deleteFiles(_ paths: [String]) {
        for path in paths {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private nonisolated static func imageDirectory() throws -> URL {
        let directory = try AppDataDirectory.url().appendingPathComponent("ClipboardImages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func simulateCommandV(targetApplication: NSRunningApplication? = nil) {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        keyDown?.flags = CGEventFlags.maskCommand
        keyUp?.flags = CGEventFlags.maskCommand
        if let processIdentifier = targetApplication?.processIdentifier {
            keyDown?.postToPid(processIdentifier)
            keyUp?.postToPid(processIdentifier)
        } else {
            keyDown?.post(tap: CGEventTapLocation.cghidEventTap)
            keyUp?.post(tap: CGEventTapLocation.cghidEventTap)
        }
    }
}

private extension String {
    var previewText: String {
        let compact = replacingOccurrences(of: "\n", with: " ")
        if compact.count <= 80 { return compact }
        return String(compact.prefix(80)) + "..."
    }
}
