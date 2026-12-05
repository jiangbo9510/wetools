import AppKit

@MainActor
final class WatermarkEditorController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    typealias DraftHandler = (String, Double) -> Void

    let panel: NSPanel
    private let localization: LocalizationManager
    private let textField = NSTextField()
    private let opacityLabel = NSTextField(labelWithString: "")
    private let percentageLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let slider = NSSlider(value: 0.35, minValue: 0.08, maxValue: 0.8, target: nil, action: nil)
    private let cancelButton = NSButton()
    private let applyButton = NSButton()
    private var previewTask: Task<Void, Never>?
    private var session = UUID()
    private var onPreview: DraftHandler?
    private var onCommit: DraftHandler?
    private var onCancel: (() -> Void)?
    private var displayedLanguage: AppLanguage?
    private weak var placementParent: NSWindow?
    private var placementParentFrame: CGRect?

    init(localization: LocalizationManager) {
        self.localization = localization
        panel = WatermarkInputPanel(
            contentRect: CGRect(x: 0, y: 0, width: 420, height: 180),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false
        )
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.delegate = self
        (panel as? WatermarkInputPanel)?.onEscape = { [weak self] in self?.cancel() }

        let content = WatermarkContentView(frame: CGRect(x: 0, y: 0, width: 420, height: 180))
        textField.frame = CGRect(x: 16, y: 130, width: 388, height: 26)
        textField.font = .systemFont(ofSize: 14)
        textField.bezelStyle = .roundedBezel
        textField.backgroundColor = .textBackgroundColor
        textField.textColor = .labelColor
        textField.delegate = self
        textField.focusRingType = .default
        opacityLabel.frame = CGRect(x: 16, y: 103, width: 280, height: 17)
        opacityLabel.font = .systemFont(ofSize: 12, weight: .medium)
        percentageLabel.frame = CGRect(x: 344, y: 103, width: 60, height: 17)
        percentageLabel.alignment = .right
        percentageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        slider.frame = CGRect(x: 14, y: 76, width: 392, height: 22)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(opacityChanged)
        hintLabel.frame = CGRect(x: 16, y: 41, width: 388, height: 28)
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 2
        cancelButton.frame = CGRect(x: 236, y: 7, width: 86, height: 30)
        cancelButton.bezelStyle = .rounded
        cancelButton.bezelColor = .controlColor
        cancelButton.contentTintColor = .labelColor
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        applyButton.frame = CGRect(x: 322, y: 7, width: 86, height: 30)
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(commit)
        for view in [textField, opacityLabel, percentageLabel, slider, hintLabel, cancelButton, applyButton] {
            content.addSubview(view)
        }
        panel.contentView = content
        panel.initialFirstResponder = textField
        panel.defaultButtonCell = applyButton.cell as? NSButtonCell
        updateStrings()
        // Warm native text layout without displaying or activating the window.
        textField.stringValue = "Mactools"
        _ = panel.fieldEditor(true, for: textField)
        panel.makeFirstResponder(textField)
        textField.selectText(nil)
        panel.makeFirstResponder(nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(invalidatePlacement),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    deinit { previewTask?.cancel() }

    var isReadyForInput: Bool {
        guard let editor = textField.currentEditor() as? NSTextView else { return false }
        return panel.isVisible && panel.isKeyWindow && editor.isEditable && editor === panel.firstResponder
    }

    func present(
        relativeTo parent: NSWindow?, text: String, opacity: Double,
        onPreview: @escaping DraftHandler, onCommit: @escaping DraftHandler, onCancel: @escaping () -> Void
    ) {
        dismiss()
        session = UUID()
        self.onPreview = onPreview
        self.onCommit = onCommit
        self.onCancel = onCancel
        if currentText != text {
            textField.stringValue = text
            textField.currentEditor()?.string = text
        }
        let value = min(max(opacity, slider.minValue), slider.maxValue)
        if slider.doubleValue != value { slider.doubleValue = value }
        refreshControls()
        updateStrings()
        let parent = parent === panel ? nil : parent
        let parentFrame = parent?.frame
        if parent == nil || placementParent !== parent || placementParentFrame != parentFrame {
            let screen = parent?.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let available = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1_200, height: 800)
            let center = parentFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
            let size = panel.frame.size
            let origin = CGPoint(
                x: min(max(center.x - size.width / 2, available.minX), available.maxX - size.width),
                y: min(max(center.y - size.height / 2, available.minY), available.maxY - size.height)
            )
            if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
            placementParent = parent
            placementParentFrame = parentFrame
        }
        let level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, parent?.level.rawValue ?? 0) + 1)
        if panel.level != level { panel.level = level }
        if panel.parent !== parent {
            panel.parent?.removeChildWindow(panel)
            parent?.addChildWindow(panel, ordered: .above)
        }
        panel.makeKeyAndOrderFront(nil)
        if let editor = textField.currentEditor() as? NSTextView, panel.firstResponder === editor {
            editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        } else {
            panel.makeFirstResponder(textField)
            textField.selectText(nil)
        }
        // Let the input window appear before invalidating the screenshot canvas.
        schedulePreview(delay: .milliseconds(32))
    }

    func dismiss(detachingFromParent: Bool = false) {
        session = UUID()
        previewTask?.cancel()
        previewTask = nil
        onPreview = nil
        onCommit = nil
        onCancel = nil
        if detachingFromParent { panel.parent?.removeChildWindow(panel) }
        if panel.isVisible { panel.orderOut(nil) }
    }

    func controlTextDidChange(_ notification: Notification) {
        refreshControls()
        schedulePreview()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commit(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { cancel(); return true }
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }

    func windowWillClose(_ notification: Notification) { dismiss(detachingFromParent: true) }

    private var currentText: String { textField.currentEditor()?.string ?? textField.stringValue }

    @objc private func commit() {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { NSSound.beep(); return }
        let opacity = slider.doubleValue
        let callback = onCommit
        dismiss()
        callback?(text, opacity)
    }

    @objc private func cancel() {
        let callback = onCancel
        dismiss()
        callback?()
    }

    @objc private func opacityChanged() {
        refreshControls()
        schedulePreview()
    }

    private func refreshControls() {
        let percentage = "\(Int((slider.doubleValue * 100).rounded()))%"
        if percentageLabel.stringValue != percentage { percentageLabel.stringValue = percentage }
        let enabled = !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if applyButton.isEnabled != enabled { applyButton.isEnabled = enabled }
    }

    @objc private func invalidatePlacement() { placementParentFrame = nil }

    private func updateStrings() {
        guard displayedLanguage != localization.language else { return }
        displayedLanguage = localization.language
        panel.title = localization.string("screenshot.watermark")
        textField.placeholderString = localization.string("screenshot.watermarkText")
        textField.setAccessibilityLabel(localization.string("screenshot.watermarkText"))
        opacityLabel.stringValue = localization.string("screenshot.watermarkOpacity")
        slider.setAccessibilityLabel(opacityLabel.stringValue)
        hintLabel.stringValue = localization.string("screenshot.watermarkOpacityHelp")
        cancelButton.title = localization.string("common.cancel")
        applyButton.title = localization.string("common.ok")
    }

    private func schedulePreview(delay: Duration = .milliseconds(16)) {
        previewTask?.cancel()
        let id = session
        previewTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.session == id, self.panel.isVisible else { return }
            self.onPreview?(self.currentText, self.slider.doubleValue)
        }
    }
}

private final class WatermarkContentView: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class WatermarkInputPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() }
        else { super.keyDown(with: event) }
    }
}
