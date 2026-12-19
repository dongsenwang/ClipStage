# ClipStage

[简体中文](README.md) | English

A native macOS 14+ menu-bar clipboard history manager with an independent bookmark column and floating screenshot comparison windows, built with Swift, AppKit, ScreenCaptureKit, Vision, and GRDB.

Left-click the menu-bar icon to open the main panel; right-click for quick actions (screenshot, close all comparison windows, settings, quit). The interface supports Simplified Chinese and English (follow system or set manually).

## Core Features

### Clipboard History with Smart Deduplication
- **Multi-type support**: plain text, RTF, HTML, PNG/TIFF images, and local file URLs. Links show host and last path segment offline; color values (`#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`, `rgba()`) render as swatches.
- **Cross-app deduplication**: exact SHA-256 fingerprint dedup plus optional normalized-content hash dedup, merging duplicates while preserving pins and copy counts.
- **Active zone + record layer + storage guards**: 20 active history items by default (pinned items don't count); overflow or deletions move to a record layer (kept 3 days by default, restorable with `⌘Z`). Hard caps for single assets, single items, and the database.
- **Multi-select and export**: `⌘`/`⌃` multi-select, `⇧` range select, rubber-band selection, invert, and drag-out export. Same-type text and files support batch copy, paste, and drag. Two paste trigger modes: confirm button (default) or double-click.

### Independent Bookmark Column (Favorite Snapshots)
- **Independent snapshot storage**: bookmarked items are stored as snapshots; they stay fully usable after the original entry is evicted, cleared, or expired. File bookmarks keep a local path reference and warn clearly if the file moves or disappears.
- **One-click row toggle**: every history row has a hollow/filled bookmark icon; click to toggle without triggering paste, drag, or clipboard writes. Also available via context menu, preview pane, and `⇧⌘M` batch bookmarking.
- **Live same-content mapping**: the bookmark column deduplicates by content hash; all history entries with identical content light up together and clear together when unbookmarked. Bookmarks coexist with pins; they are not merged.
- **Add-limit protection**: configurable limit of 10–200 (default 50) in Settings → General → Bookmark Limit. The limit only blocks additions — it never truncates the display, and lowering it never deletes existing bookmarks. Batch unbookmarking asks for confirmation and supports `⌘Z` undo.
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
- **Toolchain**: Swift 5.9+ (Xcode or Command Line Tools)

```sh
# 1. Release build
swift build -c release

# 2. Run isolated core checks (never touches your real history DB or system clipboard)
swift run clipstage-checks

# 3. Package the app (ad-hoc signing unless CODE_SIGN_IDENTITY is set)
./Scripts/build_app.sh preview

# Fixed signing identity keeps TCC permissions across upgrades:
CODE_SIGN_IDENTITY="Your Signing Identity" ./Scripts/build_app.sh preview

# 4. Optional: sandboxed verification build / DMG installer
./Scripts/build_app.sh store
./Scripts/package_preview.sh
```

> Isolated render self-test: `.build/release/ClipStage --self-test --render` (temporary database and named clipboard; no synthetic keystrokes, no changes to real data).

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
- **System permissions**:
  - **Accessibility**: only used by the non-sandboxed build for auto paste-back and smart auto-scroll; without it, copy and manual `⌘V` still work.
  - **Screen Recording**: only when you actively start a screenshot or scrolling capture.
  - **Clipboard loop prevention**: an internal `com.clipstage.from` marker prevents self write-backs from re-entering history (explicit single copy from the bookmark column excepted).

## License

MIT License. See [LICENSE](LICENSE).
