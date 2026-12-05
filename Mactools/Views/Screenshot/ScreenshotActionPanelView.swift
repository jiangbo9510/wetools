import SwiftUI

struct ScreenshotActionPanelView: View {
    @ObservedObject var localization: LocalizationManager

    let onScreenshot: () -> Void
    let onFullScreen: () -> Void
    let onScrollingScreenshot: () -> Void
    let onRecording: () -> Void
    let onOCR: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            optionButton("screenshot.area", systemImage: "selection.pin.in.out", action: onScreenshot)
            optionButton("screenshot.fullScreen", systemImage: "macwindow", action: onFullScreen)
            optionButton("screenshot.scrolling", systemImage: "rectangle.stack", action: onScrollingScreenshot)
            optionButton("action.recording", systemImage: "record.circle", action: onRecording)
            optionButton("screenshot.extractText", systemImage: "text.viewfinder", action: onOCR)

            Divider().frame(height: 22).padding(.horizontal, 3)

            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(localization.string("common.cancel"))
            .help(localization.string("common.cancel"))
        }
        .font(.system(size: 16, weight: .medium))
        .padding(7)
        .mactoolsFloatingSurface()
        .buttonStyle(MactoolsToolButtonStyle())
    }

    private func optionButton(_ titleKey: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 37, height: 32)
        }
        .accessibilityLabel(localization.string(titleKey))
            .help(localization.string(titleKey))
    }
}

extension View {
    func mactoolsFloatingSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return background(.regularMaterial, in: shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
    }
}

struct MactoolsToolButtonStyle: ButtonStyle {
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        ToolButton(configuration: configuration, isPrimary: isPrimary)
    }

    private struct ToolButton: View {
        let configuration: Configuration
        let isPrimary: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isPrimary ? Color.white : Color.primary)
                .contentShape(Rectangle())
                .background(background, in: RoundedRectangle(cornerRadius: 6))
                .opacity(isEnabled ? 1 : 0.38)
                .onHover { isHovered = $0 }
        }

        private var background: Color {
            if isPrimary {
                return Color.accentColor.opacity(configuration.isPressed ? 0.72 : 1)
            }
            if configuration.isPressed { return Color.primary.opacity(0.15) }
            if isHovered && isEnabled { return Color.primary.opacity(0.08) }
            return .clear
        }
    }
}
