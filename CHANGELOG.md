# Changelog

All notable changes to ClipStage will be documented in this file.

## [0.2.10] - 2026-12-26

Build 19.

- Prevent stale selections in Records from deleting or restoring newer copies. Undo only restores items from the original removal. If storage cleanup fails after a successful clear, the list refreshes and the message distinguishes the two outcomes.
- Apply ignore patterns to individual clipboard items and to their combined text. Check rich-text fallbacks per item and keep images paired with blank text.
- Keep the clipboard unchanged while browsing Marks in thumbnail mode. Shift-Return pastes plain text in both History and Marks.
- Preserve the current selection when a floating window changes a bookmark. Clear stale filters on reopen and leave a closed panel empty.
- Check the entire file group before copying from a floating window or viewer. A missing file leaves the clipboard intact.
- Require exact matches for ambiguous HTML, multipage TIFFs and inconsistent image representations. The database upgrade checks existing history and bookmarks without replacing original assets. The first launch may take longer for libraries with many TIFF and PNG pairs.

## [0.2.9] - 2026-12-26

Build 18.

- Undoing an unmark now uses content hashes calculated since removal to avoid duplicate bookmarks across formats. If an asset or entry exceeds the current size limit, the entire undo rolls back and can be retried.
- JSON formatting preserves large exponents such as `1e500`. Copy and save now check the formatted UTF-8 size before allocating the output and stop if it exceeds 50 MiB.
- Bookmarking an image from History or a floating window rebuilds missing or damaged thumbnails. PNG export checks the image type and end marker and can fall back to TIFF from the same clipboard item.

## [0.2.8] - 2026-12-19

Build 17.

- Add on-demand text actions to History and Marks. Format JSON, trim whitespace, or change case, then copy the result or save it as a separate history item.
- Add PNG export to image entries in History and Marks and to floating image windows.
- Let floating image windows bookmark their own snapshots after the original history entry is removed. Screenshots enter Marks only when the user bookmarks them.
- Show descriptive tooltips in inactive panels and preserve image thumbnails when bookmarking a floating snapshot after history cleanup.

- Capture text copied from preview selections in History. Enable selectable text in UTF-8 file previews and prioritize PDF selections when pressing ⌘C.
- Show navigation tooltips in inactive Quick Look previews.
- Enable text selection in JavaScript and TypeScript file previews.

## [0.2.7] - 2026-12-19

First public open-source release of ClipStage for macOS 14+.

### Highlights
- **Clipboard History & Smart Dedup**: Local SQLite (GRDB) storage supporting text, RTF, HTML, PNG/TIFF images, and file URLs; exact SHA-256 fingerprint + optional normalized content-hash dedup; active/records tiering with retention & storage capacity guard; color swatches and link titles.
- **Independent Marks Lane**: Decoupled snapshot storage for bookmarked items immune to history eviction, clearing, and expiration; always-visible clickable hollow/filled inline bookmark icons per row; real-time content-hash mapping across history rows; configurable add-only limit (10–200, default 50); confirmation for multi-unmark and `⌘Z` undo; single-item copy naturally enters history while batch copy avoids loop-back.
- **Floating Stage & A/B Compare**: Pin any history item, mark, or screenshot into floating always-on-top windows with side-by-side or opacity-overlay comparison, zoom controls, cross-Space and full-screen auxiliary display.
- **Screenshot, Annotation & Long Capture**: Smart region/window capture, built-in annotation editor (shapes, arrows, pen, mosaic, text, step numbers, spotlight), manual & smart auto-scroll long screenshot stitching, Vision OCR & QR recognition, and offline translation on macOS 26+.
- **Native macOS UX & Privacy**: Pure Swift + AppKit menu bar app, bilingual Simplified Chinese & English UI, multi-select & drag-out export, zero telemetry, 100% local `0700` storage, default password-manager & pasteboard privacy-marker exclusions.
