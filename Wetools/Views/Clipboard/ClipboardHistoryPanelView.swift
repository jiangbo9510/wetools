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

                Spacer()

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
            .buttonStyle(WetoolsToolButtonStyle())
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wetoolsFloatingSurface()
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
        let selectedItemID = selectedItem?.id
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(items[pageRange]) { item in
                        let isSelected = item.id == selectedItemID
                        ClipboardHistoryRow(item: item, localization: localization) {
                            delete(item)
                        } onPaste: {
                            paste(item)
                        }
                        .padding(.horizontal, 8)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.accentColor.opacity(0.19))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(Color.accentColor.opacity(0.42))
                                    }
                            }
                        }
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(item.id)
                    }
                }
                .padding(6)
            }
            .task(id: selectedIndex) {
                // Allow the current page to lay out its row anchors.
                await Task.yield()
                guard !Task.isCancelled, let selectedItemID else { return }
                proxy.scrollTo(selectedItemID, anchor: .center)
            }
        }
        .id(page)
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

private struct ClipboardHistoryRow: View {
    let item: ClipboardItem
    @ObservedObject var localization: LocalizationManager
    let onDelete: () -> Void
    let onPaste: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 25, height: 25)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayPreview)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(item.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .frame(width: 26, height: 28)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(WetoolsToolButtonStyle())
            .accessibilityLabel(localization.string("common.delete"))
            .help(localization.string("common.delete"))
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPaste)
        .padding(.vertical, 4)
    }

    private var displayPreview: String {
        switch item.kind {
        case .text:
            return item.preview
        case .image:
            return localization.string("clipboard.image")
        case .file:
            return item.preview
        }
    }

    private var iconName: String {
        switch item.kind {
        case .text: return "doc.text"
        case .image: return "photo"
        case .file:
            if ["mov", "mp4", "gif"].contains(item.fileType ?? "") { return "film" }
            return "doc"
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
    var onHide: (() -> Void)?
    private var globalEscapeMonitor: Any?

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
        if event.type == .keyDown {
            if Int(event.keyCode) == kVK_Escape {
                orderOut(nil)
                return
            }
            if let keyboardView, keyboardView.window === self, keyboardView.onKeyDown?(event) == true {
                return
            }
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        removeEscapeMonitor()
        super.orderOut(sender)
        onHide?()
    }

    override func close() {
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
        AXUIElementSetMessagingTimeout(application, 0.05)
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return nil }
        let element = focusedValue as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.05)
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
                if let largest = candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) {
                    return largest
                }
                if let otherScreen = visibleFrames.first(where: { $0 != screen && !$0.intersects(focusedFrame) }) {
                    return fittedFrame(in: otherScreen.insetBy(dx: 12, dy: 12), near: pointer)
                }
            }
        }
        let x = pointer.x < bounds.midX ? bounds.maxX : bounds.minX
        let y = pointer.y < bounds.midY ? bounds.maxY : bounds.minY
        return fittedFrame(in: bounds, near: CGPoint(x: x, y: y))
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
