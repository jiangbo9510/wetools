import AppKit
import ApplicationServices
import Carbon
import SwiftUI

struct ClipboardHistoryPanelView: View {
    @ObservedObject var clipboardManager: ClipboardManager
    @ObservedObject var localization: LocalizationManager

    var onClose: () -> Void
    var pasteTargetApplication: () -> NSRunningApplication?
    var onSettings: () -> Void

    @State private var selectedID: ClipboardItem.ID?

    private let pageSize = 20

    private var items: [ClipboardItem] { clipboardManager.items }

    private var selectedIndex: Int {
        items.firstIndex { $0.id == selectedID } ?? 0
    }

    private var selectedItem: ClipboardItem? {
        items.isEmpty ? nil : items[selectedIndex]
    }

    private var page: Int { selectedIndex / pageSize }

    private var pageRange: Range<Int> {
        let start = page * pageSize
        return start..<min(start + pageSize, items.count)
    }

    private var pageRangeText: String {
        guard !items.isEmpty else { return "0 - 0" }
        return "\(pageRange.lowerBound + 1) - \(pageRange.upperBound)"
    }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clipboard")
                        .font(.system(size: 25, weight: .light))
                        .accessibilityHidden(true)
                    Text(localization.string("clipboard.empty"))
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                historyList
            }

            Divider()

            HStack(spacing: 4) {
                Button {
                    onSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 29, height: 28)
                }
                .accessibilityLabel(localization.string("settings.title"))
                .help(localization.string("settings.title"))

                Button(localization.string("clipboard.clearAll")) {
                    clipboardManager.clear()
                    selectedID = nil
                }
                .padding(.horizontal, 4)
                .disabled(items.isEmpty)

                ClipboardPanelDragRegion(title: localization.string("clipboard.moveWindow"))
                    .frame(minWidth: 24, maxWidth: .infinity)
                    .frame(height: 28)

                Text(pageRangeText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 64)

                Button {
                    select(at: (page - 1) * pageSize)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 26, height: 28)
                }
                .accessibilityLabel(localization.string("clipboard.previousPage"))
                .disabled(page == 0)

                Button {
                    select(at: pageRange.upperBound)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 26, height: 28)
                }
                .accessibilityLabel(localization.string("clipboard.nextPage"))
                .disabled(pageRange.upperBound >= items.count)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .frame(width: 29, height: 28)
                }
                .accessibilityLabel(localization.string("common.cancel"))
                .help(localization.string("common.cancel"))
            }
            .buttonStyle(MactoolsToolButtonStyle())
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mactoolsFloatingSurface()
        .background(alignment: .topLeading) {
            KeyboardCaptureView(onKeyDown: handleKeyDown, onShow: { select(at: 0) })
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onAppear {
            select(at: 0)
        }
    }

    private var historyList: some View {
        ClipboardHistoryList(
            items: items, revision: clipboardManager.itemsRevision, selectedID: $selectedID, localization: localization,
            onDelete: delete, onPaste: paste
        )
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_UpArrow:
            select(at: selectedIndex - 1)
        case kVK_DownArrow:
            select(at: selectedIndex + 1)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let selectedItem else { return false }
            paste(selectedItem)
        default:
            return false
        }
        return true
    }

    private func select(at index: Int) {
        guard !items.isEmpty else { return }
        selectedID = items[min(max(index, 0), items.count - 1)].id
    }

    private func delete(_ item: ClipboardItem) {
        let index = selectedIndex
        let wasSelected = item.id == selectedItem?.id
        clipboardManager.delete(item)
        if wasSelected {
            select(at: index)
        }
    }

    private func paste(_ item: ClipboardItem) {
        let targetApplication = pasteTargetApplication()
        onClose()
        DispatchQueue.main.async {
            clipboardManager.paste(item, autoPaste: true, targetApplication: targetApplication)
        }
    }
}

private struct ClipboardHistoryList: NSViewRepresentable {
    let items: [ClipboardItem]
    let revision: Int
    @Binding var selectedID: UUID?
    let localization: LocalizationManager
    let onDelete: (ClipboardItem) -> Void
    let onPaste: (ClipboardItem) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        let table = ClipboardHistoryTable()
        table.frame = CGRect(origin: .zero, size: ClipboardHistoryPlacement.preferredSize)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 46
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.pasteClickedRow)
        table.autoresizingMask = [.width]
        scroll.documentView = table
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = { selectedID = $0 }
        coordinator.onDelete = onDelete
        coordinator.onPaste = onPaste
        let changed = coordinator.revision != revision || coordinator.language != localization.language
        coordinator.revision = revision
        coordinator.items = items
        coordinator.language = localization.language
        coordinator.imageTitle = localization.string("clipboard.image")
        coordinator.deleteTitle = localization.string("common.delete")
        guard let table = coordinator.table else { return }
        if changed { table.reloadData() }
        let index = items.firstIndex { $0.id == selectedID } ?? 0
        if !items.isEmpty, table.selectedRow != index {
            coordinator.isUpdating = true
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            coordinator.isUpdating = false
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var items: [ClipboardItem] = []
        var language: AppLanguage?
        var revision = -1
        var imageTitle = ""
        var deleteTitle = ""
        var onSelect: ((UUID) -> Void)?
        var onDelete: ((ClipboardItem) -> Void)?
        var onPaste: ((ClipboardItem) -> Void)?
        var isUpdating = false
        weak var table: ClipboardHistoryTable?
        private lazy var formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return formatter
        }()

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id = NSUserInterfaceItemIdentifier("history-row")
            let cell = tableView.makeView(withIdentifier: id, owner: self) as? ClipboardHistoryCell
                ?? ClipboardHistoryCell()
            cell.identifier = id
            let item = items[row]
            cell.title.stringValue = item.kind == .image ? imageTitle : item.preview
            cell.detail.stringValue = formatter.string(from: item.createdAt)
            let symbol: String
            switch item.kind {
            case .text: symbol = "doc.text"
            case .image: symbol = "photo"
            case .file: symbol = ["mov", "mp4", "gif"].contains(item.fileType ?? "") ? "film" : "doc"
            }
            cell.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            cell.deleteButton.target = self
            cell.deleteButton.action = #selector(deleteClickedRow)
            cell.deleteButton.toolTip = deleteTitle
            cell.deleteButton.setAccessibilityLabel(deleteTitle)
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table, items.indices.contains(table.selectedRow) else { return }
            table.scrollRowToVisible(table.selectedRow)
            onSelect?(items[table.selectedRow].id)
        }

        @objc func pasteClickedRow() {
            guard let table, items.indices.contains(table.clickedRow) else { return }
            onPaste?(items[table.clickedRow])
        }

        @objc func deleteClickedRow(_ sender: NSButton) {
            guard let table else { return }
            let index = table.row(for: sender)
            guard items.indices.contains(index) else { return }
            onDelete?(items[index])
        }

        func handleKey(_ code: Int) -> Bool {
            guard let table, !items.isEmpty else { return false }
            let current = max(0, table.selectedRow)
            let next: Int
            switch code {
            case kVK_UpArrow: next = current - 1
            case kVK_DownArrow: next = current + 1
            case kVK_PageUp: next = current - 20
            case kVK_PageDown: next = current + 20
            case kVK_Home: next = 0
            case kVK_End: next = items.count - 1
            case kVK_Return, kVK_ANSI_KeypadEnter:
                onPaste?(items[current]); return true
            case kVK_Delete:
                onDelete?(items[current]); return true
            default: return false
            }
            let index = min(max(next, 0), items.count - 1)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            return true
        }
    }
}

private final class ClipboardHistoryCell: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let icon = NSImageView()
    let deleteButton = NSButton()

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            detail.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
            icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor
            deleteButton.contentTintColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.isBordered = false
        deleteButton.contentTintColor = .secondaryLabelColor
        textField = title
        imageView = icon
        for view in [icon, title, detail, deleteButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            title.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -8),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class ClipboardHistoryTable: NSTableView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? ClipboardHistoryPanel)?.historyTable = self
    }
}

private struct ClipboardPanelDragRegion: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> ClipboardPanelDragView { ClipboardPanelDragView() }
    func updateNSView(_ view: ClipboardPanelDragView, context: Context) {
        view.toolTip = title
        view.setAccessibilityLabel(title)
    }
}

private final class ClipboardPanelDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        window?.performDrag(with: event)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        for x in [-3.0, 3.0] {
            for y in [-5.0, 0.0, 5.0] {
                NSBezierPath(ovalIn: CGRect(x: bounds.midX + x - 1, y: bounds.midY + y - 1, width: 2, height: 2)).fill()
            }
        }
    }
}

private struct KeyboardCaptureView: NSViewRepresentable {
    let onKeyDown: (NSEvent) -> Bool
    let onShow: () -> Void

    func makeNSView(context: Context) -> KeyboardCaptureNSView {
        let view = KeyboardCaptureNSView()
        view.onKeyDown = onKeyDown
        view.onShow = onShow
        return view
    }

    func updateNSView(_ nsView: KeyboardCaptureNSView, context: Context) {
        nsView.onKeyDown = onKeyDown
        nsView.onShow = onShow
    }
}

private final class KeyboardCaptureNSView: NSView {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onShow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? ClipboardHistoryPanel)?.keyboardView = self
    }
}

final class ClipboardHistoryPanel: NSPanel {
    fileprivate weak var keyboardView: KeyboardCaptureNSView?
    fileprivate weak var historyTable: ClipboardHistoryTable?
    var onHide: (() -> Void)?
    private var globalEscapeMonitor: Any?
    private var presentationTimeout: Task<Void, Never>?
    private var presentationID = UUID()
    private var hasUserInteracted = false
    private var cachedFocus: (pid: pid_t, frame: CGRect, time: TimeInterval)?

    func present(
        processID: pid_t?, primaryTop: CGFloat, visibleFrames: [CGRect], pointer: CGPoint,
        focusLookup: (@Sendable () -> CGRect?)? = nil
    ) {
        cancelPresentation()
        let id = presentationID
        hasUserInteracted = false
        let cached = cachedFocus.flatMap {
            $0.pid == processID && ProcessInfo.processInfo.systemUptime - $0.time < 0.5 ? $0.frame : nil
        }
        let show: (CGRect?) -> Void = { [weak self] focus in
            guard let self, self.presentationID == id else { return }
            self.presentationTimeout?.cancel()
            self.presentationTimeout = nil
            self.setFrame(ClipboardHistoryPlacement.frame(
                visibleFrames: visibleFrames, focusedFrame: focus, pointer: pointer
            ), display: false)
            if !self.isVisible { self.makeKeyAndOrderFront(nil) }
        }
        if cached != nil {
            show(cached)
        } else {
            // A slow or unresponsive AX provider must not block the shortcut.
            presentationTimeout = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                show(nil)
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let focusedFrame: CGRect?
            if let focusLookup { focusedFrame = focusLookup() }
            else {
                focusedFrame = processID.flatMap {
                    ClipboardHistoryPlacement.focusedFrame(processID: $0, primaryTop: primaryTop)
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.presentationID == id else { return }
                if let focusedFrame, let processID {
                    self.cachedFocus = (processID, focusedFrame, ProcessInfo.processInfo.systemUptime)
                }
                if !self.isVisible {
                    show(focusedFrame)
                } else if !self.hasUserInteracted, let focusedFrame, self.frame.intersects(focusedFrame) {
                    show(focusedFrame)
                }
            }
        }
    }

    func cancelPresentation() {
        presentationID = UUID()
        presentationTimeout?.cancel()
        presentationTimeout = nil
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if !isVisible { keyboardView?.onShow?() }
        super.makeKeyAndOrderFront(sender)
        guard globalEscapeMonitor == nil else { return }
        globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard Int(event.keyCode) == kVK_Escape else { return }
            DispatchQueue.main.async {
                self?.orderOut(nil)
            }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown].contains(event.type) {
            hasUserInteracted = true
        }
        if event.type == .keyDown {
            if Int(event.keyCode) == kVK_Escape {
                orderOut(nil)
                return
            }
            if let coordinator = historyTable?.delegate as? ClipboardHistoryList.Coordinator,
               coordinator.handleKey(Int(event.keyCode)) { return }
            if let keyboardView, keyboardView.window === self, keyboardView.onKeyDown?(event) == true {
                return
            }
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        cancelPresentation()
        removeEscapeMonitor()
        super.orderOut(sender)
        onHide?()
    }

    override func close() {
        cancelPresentation()
        removeEscapeMonitor()
        super.close()
        onHide?()
    }

    private func removeEscapeMonitor() {
        if let globalEscapeMonitor {
            NSEvent.removeMonitor(globalEscapeMonitor)
            self.globalEscapeMonitor = nil
        }
    }
}

enum ClipboardHistoryPlacement {
    static let preferredSize = CGSize(width: 388, height: 352)

    static func focusedFrame(processID: pid_t, primaryTop: CGFloat) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.025)
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        let element = focusedValue as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.025)
        var selectedRange: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRange) == .success,
           let selectedRange {
            var caretValue: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element, kAXBoundsForRangeParameterizedAttribute as CFString, selectedRange, &caretValue
            ) == .success, let caretValue, CFGetTypeID(caretValue) == AXValueGetTypeID() {
                var caret = CGRect.zero
                if AXValueGetValue(caretValue as! AXValue, .cgRect, &caret),
                   caret.origin.x.isFinite, caret.origin.y.isFinite, caret.height > 0, caret.height < 200 {
                    return CGRect(x: caret.minX, y: primaryTop - caret.maxY, width: max(2, caret.width), height: caret.height)
                }
            }
        }
        var values: CFArray?
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [.stopOnError], &values) == .success,
              let values = values as? [AnyObject], values.count == 2,
              CFGetTypeID(values[0]) == AXValueGetTypeID(),
              CFGetTypeID(values[1]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &size),
              origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(x: origin.x, y: primaryTop - origin.y - size.height, width: size.width, height: size.height)
    }

    static func frame(visibleFrames: [CGRect], focusedFrame: CGRect?, pointer: CGPoint) -> CGRect {
        let focusCenter = focusedFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
        let screen = focusCenter.flatMap { center in visibleFrames.first { $0.contains(center) } }
            ?? visibleFrames.first { $0.contains(pointer) } ?? visibleFrames.first
            ?? CGRect(origin: pointer, size: preferredSize)
        let bounds = screen.insetBy(dx: 12, dy: 12)
        if let focusedFrame {
            let blocked = focusedFrame.insetBy(dx: -10, dy: -10).intersection(bounds)
            if !blocked.isEmpty {
                let freeSpaces = [
                    CGRect(x: blocked.maxX, y: bounds.minY, width: bounds.maxX - blocked.maxX, height: bounds.height),
                    CGRect(x: bounds.minX, y: bounds.minY, width: blocked.minX - bounds.minX, height: bounds.height),
                    CGRect(x: bounds.minX, y: blocked.maxY, width: bounds.width, height: bounds.maxY - blocked.maxY),
                    CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: blocked.minY - bounds.minY)
                ]
                let candidates = freeSpaces.compactMap { space -> CGRect? in
                    guard space.width >= 295, space.height >= 112 else { return nil }
                    return fittedFrame(in: space, near: CGPoint(x: blocked.minX, y: blocked.maxY))
                }
                if let nearest = candidates.min(by: { lhs, rhs in
                    func score(_ rect: CGRect) -> CGFloat {
                        let dx = max(rect.minX - pointer.x, 0, pointer.x - rect.maxX)
                        let dy = max(rect.minY - pointer.y, 0, pointer.y - rect.maxY)
                        return dx * dx + dy * dy + (preferredSize.width * preferredSize.height - rect.width * rect.height)
                    }
                    return score(lhs) < score(rhs)
                }) {
                    return nearest
                }
                if let otherScreen = visibleFrames.first(where: { $0 != screen && !$0.intersects(focusedFrame) }) {
                    return fittedFrame(in: otherScreen.insetBy(dx: 12, dy: 12), near: pointer)
                }
            }
        }
        return fittedFrame(in: bounds, near: CGPoint(x: pointer.x + 12, y: pointer.y - 12))
    }

    private static func fittedFrame(in bounds: CGRect, near anchor: CGPoint) -> CGRect {
        let width = min(preferredSize.width, bounds.width)
        let height = min(preferredSize.height, bounds.height)
        return CGRect(
            x: min(max(anchor.x, bounds.minX), bounds.maxX - width),
            y: min(max(anchor.y - height, bounds.minY), bounds.maxY - height),
            width: width,
            height: height
        )
    }
}
