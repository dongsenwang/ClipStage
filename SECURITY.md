# Security & Privacy Policy

## Local-Only Data Boundary
- ClipStage stores clipboard history, marks snapshots, and thumbnails locally under `~/Library/Application Support/ClipStage/` with `0700` directory permissions and `0600` thumbnail/temp file permissions.
- ClipStage does not transmit clipboard data over the network.
- The local SQLite database is stored in plaintext. ClipStage is not a password vault; sensitive content should be excluded via the built-in ignored-apps list, privacy pasteboard markers, or plain-text ignore regular expressions.
- Mosaic annotations are visual obfuscation only; use irreversible solid coverage for sensitive information.

## Reporting a Vulnerability
If you discover a security issue in ClipStage, please open a private security advisory on GitHub or contact the repository maintainer directly rather than posting exploit details publicly.
