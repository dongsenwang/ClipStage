# ClipStage

[简体中文](README.md) | English

A native macOS 14+ menu-bar clipboard history manager with an independent bookmark column and floating screenshot comparison windows, built with Swift, AppKit, ScreenCaptureKit, Vision, and GRDB.

Left-click the menu-bar icon to open the main panel; right-click for quick actions (screenshot, close all comparison windows, settings, quit). The interface supports Simplified Chinese and English (follow system or set manually).

## Download and Install

The [v0.2.10 release (build 19)](https://github.com/dongsenwang/ClipStage/releases/tag/v0.2.10) includes an [Apple silicon DMG](https://github.com/dongsenwang/ClipStage/releases/download/v0.2.10/ClipStage-0.2.10-build19-arm64.dmg) for macOS 14 or later.

1. Open the downloaded DMG and drag `ClipStage.app` onto the **Applications** shortcut. When upgrading, quit the running copy from the menu bar first.
2. Open ClipStage from **Applications** in Finder. Click the ClipStage menu-bar icon or press `⌥⌘V` to open the main panel.
3. The release is signed with the local development certificate `ClipStage Local Dev` and has not been notarized by Apple. If macOS warns that it cannot verify the developer, verify the download source and SHA-256 below, then find ClipStage in **System Settings → Privacy & Security**, select **Open Anyway**, and confirm. On older macOS versions that offer it, you can Control-click the application in Finder and choose **Open**. On macOS 15 Sequoia and later, use **Privacy & Security**. Ad-hoc signed builds you compile locally can show a similar notice. [Apple Support](https://support.apple.com/en-us/102445) · [Sequoia change notes](https://developer.apple.com/news/?id=saqachfa)

DMG SHA-256 for build 19

```text
6d4f72fda40d8598d2c44d151685675f40e8483e13267e7616efdded2bca72dd
```

## Screenshots

![Main panel with clipboard history filters and the selected Marks tab](docs/screenshots/marks-panel.png)

![Floating comparison window showing sample text](docs/screenshots/floating-comparison.png)

![Screenshot editor showing a synthetic capture and annotation tools](docs/screenshots/screenshot-editor.png)

## Core Features

### Fixes in 0.2.10

- In **Records**, an old selection can no longer delete or restore an item you have copied again or moved back to Records. If the list changes while you confirm Clear Records, ClipStage refreshes the list and asks you to select again.
- **Ignore rules** check each item’s text and the combined text joined by newlines. Any match skips the whole copy. Blank text no longer causes an image in the same item to be dropped.
- In **thumbnail mode**, browsing Marks leaves the clipboard unchanged. Browsing History still updates it. Press `↩` to keep formatting or `⇧↩` to paste plain text.
- Changing an image bookmark in a **floating window** preserves the current selection if it still exists. Reopening the panel with All selected shows the full list. If any file in a group has moved or been deleted, the floating window warns you and leaves the clipboard unchanged.
- **Smart deduplication** now requires an exact match for HTML with ambiguous entities or whitespace, multipage TIFFs, and items whose PNG and TIFF have different pixels. This prevents one item from overwriting another.

On the first launch after upgrading, ClipStage checks existing HTML and items containing both TIFF and PNG in History and Marks. This may take longer if you have many such images. The upgrade cannot recover content already overwritten by earlier versions.

### Smart Actions and Screenshot Saving

Select text in a text, plain-text file (including JavaScript and TypeScript sources), or PDF preview and press ⌘C to copy it to History.

- Select a text item in History or Marks and open **Smart Actions** from its context menu. Format a JSON object or array, trim leading and trailing whitespace, or change case. Copy the result or save it as a separate history item.
- Screenshots enter History and can be opened in a floating comparison window. Use the bookmark button on the row or image window to keep a screenshot. History, Marks, and image comparison windows also offer **Save as PNG…**. An open window can save its image after the original history entry is removed.
- Menu-bar and floating windows show tooltips while the app is inactive. Images bookmarked from a floating window get a thumbnail even after the original history entry is removed.

### Clipboard History with Smart Deduplication
- **Multi-type support**: plain text, RTF, HTML, PNG/TIFF images, and local file URLs. Links show host and last path segment offline; color values (`#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`, `rgba()`) render as swatches.
- **Cross-app deduplication**: exact SHA-256 fingerprint dedup plus optional normalized-content hash dedup, merging duplicates while preserving pins and copy counts.
- By default, **History** keeps 20 items plus any pinned items. Overflow and manually removed items move to Records for up to three days by default. Use Restore in Records, or press `⌘Z` in History to undo the most recent manual removal that still applies. Size limits can be set for individual assets, items, and the database.
- **Multi-select and export**: `⌘`/`⌃` multi-select, `⇧` range select, rubber-band selection, invert, and drag-out export. Same-type text and files support batch copy, paste, and drag. Two paste trigger modes: confirm button (default) or double-click.

### Independent Bookmark Column (Favorite Snapshots)
- **Independent snapshot storage**: bookmarked items are stored as snapshots; they stay fully usable after the original entry is evicted, cleared, or expired. File bookmarks keep a local path reference and warn clearly if the file moves or disappears.
- **One-click row toggle**: every row in History and Marks has a hollow or filled bookmark icon; click to toggle without triggering paste, drag, or clipboard writes. Also available via context menu, preview pane, and `⇧⌘M` batch bookmarking.
- **Live same-content mapping**: bookmarks use a content hash when available and fall back to the exact fingerprint. History entries matching the same bookmark show and clear their icons together. Pins and bookmarks can appear on the same row.
- **Add-limit protection**: configurable limit of 10–200 (default 50) in Settings → General → Bookmark Limit. The limit only blocks additions — it never truncates the display, and lowering it never deletes existing bookmarks. Batch unbookmarking asks for confirmation. In Marks, `⌘Z` restores the last unbookmark, including one performed with the inline button.
- **Copy semantics**: single explicit copy/paste from the bookmark column enters history naturally; batch copy/paste does not re-enter item by item.

### Floating Comparison Windows and Preview
- **Floating stage windows**: pin any history item, bookmark, or screenshot as a floating window — multiple independent always-on-top windows, gesture zoom, opacity slider, text selection copy, side-by-side or overlay A/B comparison, works across Spaces and over full-screen apps.
- **Quick preview**: hover detail preview, Space quick look (Quick Look / PDFKit / original image / full text), and standalone windows.

### Screenshots, Annotation, Scrolling Capture, OCR / Translation
- **Smart selection**: region and window capture auto-detect windows and inner regions; single-display captures crop at native pixels, multi-display composites at the highest scale.
- **Built-in editor**: rectangle, ellipse, emoji, arrow, pen, mosaic, text, step numbers, and spotlight annotations, with undo/redo, zoom, save-as, share, pin, and copy.
- **Scrolling long screenshots**: manual scroll or smart auto-scroll stitching with bottom detection and debounce; switch back to manual mid-capture or press `Esc` to keep the stitched part.
- **Local OCR and translation**: Apple Vision recognizes text and QR codes locally; macOS 26+ supports system offline translation.

### Low-Overhead Residency
- Panel, settings, comparison windows, and capture modules are created lazily; closing the panel releases list and image-preview caches. Timers pause automatically on lock, sleep, or paused capture.
- Modes: lightweight residency (plain text only), history-hotkey only, paused capture, and adjustable poll interval (250 / 500 / 1000 ms).

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌥⌘V` | Show / hide history panel |
| `⌘F` | Focus search |
| `↩` / `⇧↩` | Paste selection / paste as plain text |
| `⌘1`–`⌘9` | Paste filtered result 1–9 |
| `Space` | Toggle quick look |
| `⌘O` / `⌥↩` | Open in new window / open floating comparison |
| `⌘M` / `⇧⌘P` | Thumbnail mode / pin panel |
| `⌘P` / `⇧⌘M` | Pin / unpin, bookmark / unbookmark |
| `⌘A` / `⌘⌫` / `⌘Z` | Select all / delete (unbookmark in bookmark column) / undo |
| `⌘K` / `⌘,` / `Esc` | Clear unpinned history / settings / clear search or close |
| `⇧⌘C` / `⇧⌘X` | A/B side-by-side compare / swap A and B |
| `⌥⌘S` / `⌥⌘W` / `⇧⌘L` | Region / window / scrolling capture |
| `⌘D` / `⌘W` / `⌥⌘H` | Duplicate / close / close all comparison windows |

All four global hotkeys can be re-recorded with conflict detection in Settings → Shortcuts.

## Requirements and Build

- **System**: macOS 14.0+ (offline translation needs macOS 26+ and the matching system language pack)
- **Building from source**: Xcode or Command Line Tools with the macOS 26 SDK or newer. The SwiftPM manifest declares tools version 5.9.

```sh
# 1. Release build
swift build -c release

# 2. Run isolated core checks (never touches your real history DB or system clipboard)
swift run clipstage-checks

# 3. Package the app (ad-hoc signing unless CODE_SIGN_IDENTITY is set)
./Scripts/build_app.sh preview

# A fixed signing identity helps maintain continuity. macOS may ask for permissions again.
CODE_SIGN_IDENTITY="Your Signing Identity" ./Scripts/build_app.sh preview

# 4. Optional: sandboxed verification build
./Scripts/build_app.sh store
```

`./Scripts/package_preview.sh` packages the app already installed at `/Applications/ClipStage.app` into a DMG.

Run `.build/release/ClipStage --self-test --render` for isolated rendering. It uses a temporary database and a dedicated named pasteboard and sends UI events only to its test windows.

## Architecture

| SwiftPM Target | Directory | Responsibility |
| --- | --- | --- |
| `ClipStageCore` | `Sources/ClipStageCore` | Content model, classification and ignore rules, SHA-256 fingerprints, search, retention policy, scroll-offset matching |
| `ClipStageStore` | `Sources/ClipStageStore` | GRDB + SQLite migrations (history, assets, bookmark snapshots, capacity guards, thumbnail recycling) |
| `ClipStageKit` | `Sources/ClipStageKit` | Clipboard polling/writing, permissions, global hotkeys, ScreenCaptureKit capture, long-image stitching, paste-back |
| `ClipStageUI` | `Sources/ClipStageUI` | AppKit main panel, history/bookmark columns, floating comparison windows, screenshot editor, settings, localization |
| `ClipStage` | `Sources/ClipStage` | App entry, single-instance file lock, lifecycle, menu-bar control |
| `ClipStageChecks` | `Sources/ClipStageChecks` | Isolated automated core checks (`clipstage-checks`) |

## Privacy and Permissions

- **100% local storage**: clipboard history, bookmarks, and thumbnails live in `~/Library/Application Support/ClipStage/` (directory `0700`, thumbnails and temp exports `0600`). No network upload, no cloud sync.
- **Plaintext and ignore rules**: the local database is plaintext — ClipStage is not a password manager. By default it skips system privacy/transient markers (`ConcealedType`, `TransientType`, `AutoGeneratedType`) and common password managers (1Password, Bitwarden, KeePassXC, Apple Passwords, LastPass), with custom ignore apps and plain-text regex supported. Already-saved bookmarks are not retroactively purged when ignore rules change.
- For **mixed formats**, ClipStage checks each item’s plain text first. If it is missing or blank, ClipStage uses text from RTF or the raw UTF-8 HTML, depending on which formats are enabled. Filtering does not render HTML.
- **System permissions**:
  - **Accessibility**: only used by the non-sandboxed build for auto paste-back and smart auto-scroll; without it, copy and manual `⌘V` still work.
  - **Screen Recording**: only when you actively start a screenshot or scrolling capture.
  - **Clipboard loop prevention**: an internal `com.clipstage.from` marker prevents self write-backs from re-entering history (explicit single copy from the bookmark column excepted).

## License

MIT License. See [LICENSE](LICENSE).
