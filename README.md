# Mactools

<p align="center">
  <img src="Mactools/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128.png" width="96" alt="Mactools icon">
</p>

<p align="center">
  A native macOS menu bar utility for screenshots, screen recording, and clipboard history.
</p>

<p align="center">
  English | <a href="README_CN.md">简体中文</a>
</p>

## Features

### Clipboard history

- Automatically keeps a local history of copied text and images.
- Browse previous clipboard entries with the arrow keys; the selected entry stays visible.
- Selecting an older entry moves it to the top of the history.
- Optional automatic paste returns the selected content directly to the previously focused app.
- Configure the maximum number of saved entries.
- Press Escape to close the history popup, or drag its footer to reposition it.

### Screenshots

- Capture a selected area, an application window, or the full screen.
- Keep the selected region at normal brightness while dimming the surrounding screen.
- Move an unedited selection to capture another area with the same dimensions.
- Save the result as PNG or copy it directly to the clipboard.

### Scrolling screenshots (experimental)

- Select a region and start capture, then scroll manually while watching a compact live preview.
- The preview grows from verified new content rather than repeatedly replacing the whole image.
- Stop capture, copy the result, or save it as PNG. Scrolling screenshot annotation is not supported.
- Capture depends on the target content and macOS screen capture services; review the result before using it.

### Screenshot annotation

- Rectangle, ellipse, line, arrow, and freehand drawing tools.
- Adjustable colors and line widths.
- Multiline text with standard font sizes and editable text boxes.
- Highlight, mosaic, watermark, and QR code recognition.
- Select, move, edit, or delete existing annotations.
- Pin a screenshot above other windows for reference.

### OCR and online translation

- Extract text from screenshots using Apple Vision.
- Edit and copy recognized text from a standalone result window.
- Translate recognized text through Google's online translation service. This requires an internet connection and sends the recognized text to Google.
- The default target follows the app's language setting; choose another target from the language menu.
- OCR runs locally. Translation is not a built-in macOS translation feature; neither feature requires an LLM configuration or API key.

### Screen recording

- Record a selected area or the full screen as MP4.
- Optionally capture microphone audio, with a permission request on first use.
- Pause, resume, and stop from a compact floating control bar.
- Preview the recording, play or pause it, and seek through the timeline.
- Download the MP4 or copy it to the clipboard.

### Shortcuts and languages

- Customizable global shortcuts for the screenshot tool and clipboard history.
- Menu bar access remains available when a shortcut conflicts with another app.
- English and Simplified Chinese interfaces.
- The default language follows macOS: Chinese systems use Simplified Chinese, and other systems use English.

## Privacy

Mactools stores its history and capture files locally, but translation is an online feature:

- Clipboard history is stored locally on your Mac.
- OCR uses Apple Vision on your Mac. Using OCR alone does not send the recognized text to the translation service.
- When you choose **Translate**, the recognized text and target language are sent to Google's translation endpoint, `translate.googleapis.com`, over HTTPS. This is a translation request, not Google account or cloud-drive synchronization.
- The translation request does not attach the screenshot, screen recording, or clipboard history. However, the recognized text itself leaves your Mac and is processed by Google.
- No LLM configuration or third-party API key is required.
- Do not use online translation for text that must remain on your device.

## Requirements

- Apple Silicon Mac
- macOS 13 or later
- macOS 14 or later is recommended for the complete screenshot experience
- Screen Recording permission for screenshots and screen recording
- Accessibility permission for automatic paste and simulated input

Permissions can be managed in **System Settings > Privacy & Security**. After changing Screen Recording permission, quit and reopen Mactools.

## Install

1. Download the latest DMG from [GitHub Releases](https://github.com/jiangbo9510/wetools/releases/latest).
2. Open the DMG and drag Mactools into Applications.
3. Launch Mactools and grant the requested macOS permissions.

Existing settings and clipboard history are migrated automatically on upgrade. Original data is kept as a backup; upgrading does not clear your history.

Current public builds are ad-hoc signed and not notarized. On first launch, macOS may require approval in **System Settings > Privacy & Security**.

## Usage

Mactools stays in the macOS menu bar.

1. Open the screenshot tool from the menu bar or its global shortcut.
2. Choose Screenshot, Scrolling Screenshot, or Screen Recording.
3. Drag to select an area, or point at an application window and click.
4. Use the floating controls to annotate, save, copy, pin, recognize text, or start recording.

Open Clipboard History from the menu bar or its shortcut, browse with the arrow keys, then press Enter or click an entry to restore it. Automatic paste uses your configured preference. Press Escape to dismiss the popup.

## Current limitations

- Scrolling screenshot is available but experimental. Some content or unresponsive macOS capture sessions may prevent capture or reliable stitching.
- Online translation requires access to Google's service and is not an offline feature.
- Screen recordings are exported as MP4; GIF recording is not supported.
- Microphone recording requires permission the first time it is enabled.
- Public builds are not yet notarized with Apple Developer ID.

## Build from source

Open `Mactools.xcodeproj` in Xcode and run the `Mactools` scheme on an Apple Silicon Mac.

Useful commands:

```sh
make run
make test
make release-local
```

## License

No open-source license has been added yet. All rights are reserved unless a license is added to this repository.
