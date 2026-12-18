<div align="center">

<img src="docs/assets/readme/hero.svg" alt="Capture — native Mac screenshots, styling and local screen recording" width="100%">

# Capture beautifully. Share effortlessly.

A native macOS app for capturing, styling and sharing what is on your screen.

[简体中文](README.md) · **English**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-24233f?style=flat-square)](docs/distribution.md)
[![Apple Silicon](https://img.shields.io/badge/Apple_Silicon-arm64-7763c6?style=flat-square)](https://github.com/why-evolving/capture/releases/tag/v0.14.0)
[![Public Preview](https://img.shields.io/badge/Preview-v0.14.0-458caa?style=flat-square)](https://github.com/why-evolving/capture/releases/tag/v0.14.0)
[![AGPL-3.0-only](https://img.shields.io/badge/License-AGPL--3.0--only-69978b?style=flat-square)](LICENSE)

**[↓ Download for Mac](https://github.com/why-evolving/capture/releases/download/v0.14.0/Capture-0.14.0-mac-arm64.zip)** · [What’s new in 0.14.0](CHANGELOG.md) · [All releases](https://github.com/why-evolving/capture/releases) · [Quick start](#quick-start) · [Documentation](docs/README.md)

</div>

<br>

<img src="docs/assets/readme/editor.png" alt="Actual Capture editor: tools on the left, screenshot preview in the center, background and presets on the right" width="100%">

<p align="center"><sub>Actual app UI · App-generated sample content · The current app interface is primarily in Chinese</sub></p>

## A shorter path from capture to share

| Capture a moment | Make it your own | Record the process |
| --- | --- | --- |
| Open with a shortcut, freeze the scene and select. Copy immediately or move and resize before confirming. | Add backgrounds, padding, corners, shadows and window frames. Save a favorite combination as your default. | Select directly with a separate shortcut, then count down to recording. Control system audio and microphone independently. |

### Keep the moment still

- **Frozen selection** preserves the scene when selection begins, including hover menus and temporary states.
- **Hover to preview a window**, then click to lock it. Drag for a free selection instead. Hold Space while dragging to reposition the whole box; release Space to continue sizing.
- **Quick or precise**: capture a region, window or full screen. Switch between immediate capture and an adjustable selection; drag inside, resize at the edges and press Return to confirm.
- **Ready to paste**: copy automatically, then use the thumbnail to edit, save or pin the image.
- **Fit a card**: click the pixel dimensions to preview a tighter boundary before applying it.
- **Work with longer content**: stitch up or down, correct seams and trim the ends. Select 2–6 recent shots in order to assemble a comparison.

### Give every screenshot a style

- Gradient, aurora, solid, transparent and image backgrounds, with padding, rounded corners and shadows.
- Light or dark Mac window decorations; extract a palette from your screenshot or choose your own colors.
- Turn on automatic styling and choose **沿用上次** (last used). Pick a preset in a new screenshot’s editor and it sticks across captures and restarts. Choose **固定使用** to pin one instead.
- Name, preview, search, import and export presets. Apply a style to this shot only without changing what comes next.
- Copy and export share the same final render. Preview zoom does not determine export resolution; 100% preserves source pixels.

<details>
<summary><strong>Explore the preset manager</strong></summary>
<br>
<img src="docs/assets/readme/presets.png" alt="Preset manager with named styles, a sample preview, the last-used preset and an automatic styling toggle" width="100%">
</details>

### Mark up the selection before you copy

Add arrows, shapes, freehand strokes, text and numbered steps directly on the frozen screen. Emphasize a detail with a spotlight, label or watermark, or brush over private areas. In quick capture mode, hold **Option** as you release the mouse to mark up just this shot. Release normally to copy immediately.

- **Change one mark:** click an arrow shaft or the edge of a box, then open its appearance button. The other marks keep their color and width.
- **Set the next stroke:** choose the arrow or box tool and open **下一笔** (next stroke). Pick a swatch or enter a hex color; adjust the width from 1 to 12 pt in half-point steps.
- **Share sensitive content:** cover it with solid redaction and copy or export a PNG. Editable projects retain the original selection.

<img src="docs/assets/readme/selection.png" alt="A selected blue 5 pt arrow beside an unchanged red box, with the appearance panel open and Copy below the selection" width="100%">

### Extract text, redact and check the result

- Click a line on the image, correct it and copy just that text. Inspect QR codes or cover a whole code with a solid block. Optional pre-copy review lets you add missing redactions by hand.
- After an edit, the clipboard still holds the previous version. Copy again or copy and save a PNG together. **Copy without styling keeps crops, marks and redactions. Copy original bypasses them.**
- Browse recent work from the thumbnail, zoom or temporarily hide pinned images and save editable `.capture` projects.

> Recognition can miss details, and partially obscured QR codes may still scan. Check the final PNG before sharing. Editable projects retain the original. Capture reads v1/v2 projects. Capture scale and new effects may require v3/v4; open those projects with 0.14.0.

### Record quickly, with room to fine-tune

<table>
<tr>
<td width="54%" valign="top">

**Start with a selection**<br>
Use the recording shortcut and drag a region. Releasing the mouse starts the configured countdown with your remembered settings.

**Adjust when you need to**<br>
Switch to adjustable selection, move the frame, resize using its eight handles and press Return to begin. Cancel the countdown or return to adjustment at any time before recording starts.

**Choose what gets recorded**<br>
Record a region, window or full screen. Toggle system audio and microphone separately, adjust their volumes, and choose the microphone device, resolution limit, frame rate, cursor visibility and countdown.

**Finish and share**<br>
Check the audio meters, mute a source or pause. Preview an MP4, trim its ends and save a video or GIF copy. Screenshot presets do not apply to recordings.

</td>
<td width="46%" align="center">
<img src="docs/assets/readme/recording.png" alt="Actual recording settings: quick or adjustable selection, capture scope, system audio, microphone, quality, frame rate and countdown" width="100%">
</td>
</tr>
</table>

### Need just a few seconds? Record a GIF

Choose **录 GIF** from the menu bar and select a region. Switch between video and GIF without losing your selection. Silent GIFs have a 5, 10 or 15 second limit, with profiles up to 640 px at 10 fps or 960 px at 15 fps. Stop early at any time.

<img src="docs/assets/readme/gif.png" alt="Quick GIF toolbar: region capture, compact profile, 10-second limit and three-second countdown" width="100%">

## Quick start

1. **[Download the v0.14.0 preview](https://github.com/why-evolving/capture/releases/tag/v0.14.0)**, unzip it and move `Capture.app` into Applications. Xcode is not required to run the app.
2. Open Capture and use its menu bar item. Follow the welcome screen to grant screen recording access. Grant microphone access only if you want to record it, and relaunch if macOS requests it.
3. Use the screenshot shortcut, select a region and paste. Open the resulting thumbnail when you want to edit.

| Action | Default shortcut |
| --- | --- |
| Capture a region | <kbd>⇧ Shift</kbd> + <kbd>⌘ Command</kbd> + <kbd>2</kbd> |
| Open recording / stop an active recording | <kbd>⇧ Shift</kbd> + <kbd>⌘ Command</kbd> + <kbd>7</kbd> |
| Confirm an adjusted selection | <kbd>Return</kbd> |
| Cancel selection | <kbd>Esc</kbd> |

Change either shortcut independently in Settings. The recording shortcut remembers whether you last chose video or GIF.

> [!IMPORTANT]
> This is an **Apple Silicon preview** declaring macOS 14 as the minimum. Older systems and all hardware combinations have not been fully validated. The app is **not Developer ID signed or notarized by Apple**. If macOS blocks a trusted download, try opening it first, then choose Open Anyway in System Settings → Privacy & Security. See [Apple's guide](https://support.apple.com/en-us/102445) and the [installation notes](docs/distribution.md).

<details>
<summary>Verify your download</summary>

Download the ZIP and its `.zip.sha256` file from the same release. In their directory, run:

```sh
shasum -a 256 -c Capture-0.14.0-mac-arm64.zip.sha256
```

`OK` confirms the file matches the supplied checksum. Get both files from this repository's Release page.

</details>

## Keep it local

Screenshots, recordings and OCR are processed on your Mac. No account or project-operated cloud service is required. Local history is optional, and you choose destinations in the system share sheet. macOS manages screen and microphone permissions.

Optional auto-scroll and recording shortcut hints need additional system permissions. You can still scroll manually and record without these features. See [Security and privacy](SECURITY.md).

**Not available:** Intel, Windows or iOS builds; camera picture-in-picture; multitrack video editing; video background styling; cloud sharing links.

## For developers

SwiftUI + AppKit UI, ScreenCaptureKit capture, Vision OCR and AVFoundation media processing. **No external Swift package dependencies.**

Use an Apple Silicon Mac with Swift 6 and Command Line Tools or Xcode:

```sh
git clone https://github.com/why-evolving/capture.git
cd capture
zsh scripts/test.sh
swift build -c release
```

To build a runnable `.app`, prepare and pin your own local signing identity first:

```sh
python3 scripts/signing.py setup
zsh scripts/build.sh .build/release-candidate
open .build/release-candidate/Capture.app
```

For source builds only, setup creates or reuses an identity in your user keychain and grants the local certificate trust for code signing only. See [CONTRIBUTING.md](CONTRIBUTING.md) for build, verification and contribution details.

| Explore | Links |
| --- | --- |
| Product and interaction | [Requirements](docs/product/requirements.md) · [UI specification](docs/design/ui-spec.md) |
| Engineering and validation | [Technical design](docs/engineering/technical-design.md) · [Test plan](docs/testing/test-plan.md) · [CI](https://github.com/why-evolving/capture/actions) |
| Releases and collaboration | [Changelog](CHANGELOG.md) · [Distribution](docs/distribution.md) · [Report an issue](https://github.com/why-evolving/capture/issues) |
| Security and provenance | [Security policy](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Showcase image sources](docs/assets/readme/README.md) |

Supporting documentation is currently primarily in Chinese. Use app-generated examples when reporting issues; do not upload personal screenshots, recordings, secrets or projects containing unredacted originals. Maintenance is best effort. Feedback and contributions are welcome.

## License

[**AGPL-3.0-only**](LICENSE). Commercial use and paid distribution are permitted. Distribution of covered software requires corresponding source under the license; modified versions offering network interaction also fall under Section 13. See [NOTICE](NOTICE) and the [Chinese explanation](LICENSE.zh-CN.md).

---

<p align="center"><sub>Capture · Native macOS · Your captures, in your hands.</sub></p>
