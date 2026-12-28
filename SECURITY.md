# Security Policy

## Reporting a Vulnerability

If you discover a security issue in My Mac Perfection (especially around Accessibility key interception, Face Unlock, Finder right-click command signing, file cleanup/uninstallation, clipboard privacy, or Sparkle updates), please report it privately instead of opening a public issue:

- Use GitHub Security Advisories (**Security → Advisories → Report a vulnerability**) on this repository.

Please include the app version, macOS version, and minimal reproduction steps.

## Security Model

- **Local data:** No analytics or usage tracking. Crash reports are sent only with the user's consent (Settings → Diagnostics), contain no clipboard, screenshots, face data, names or file paths, go to the developer's own server over HTTPS, and are deleted within 90 days.
- **Clipboard privacy:** Clipboard history is stored locally in `clipboard.sqlite` with owner-only (`0600`) permissions and excluded from Time Machine backups. Password managers and transient/concealed pasteboard types are excluded.
- **Face Unlock (experimental, off by default):** Recognition runs locally. The face print and the Mac password are stored together in one file encrypted with a Secure Enclave key plus a random value in the login keychain. The password is typed only into the system lock screen. After five misses or 48 hours the password is required. A regular camera has no depth sensor: photos are rejected, but a video of the owner or a close look-alike may pass, so it is weaker than Touch ID.
- **Safe deletion:** Cleanup validates every path against allowed roots (`SafePaths`), rejects symlinks escaping roots and `..` traversals, and moves files to the Trash rather than deleting permanently (except explicit Xcode Simulator removals with confirmation).
- **Signed IPC:** Finder right-click extension commands are HMAC-signed with a per-user secret key so untrusted processes cannot trigger file operations.
- **Signed updates:** Sparkle appcast releases are signed with an EdDSA key (`SUPublicEDKey` in `Info.plist`) and verified before installation.
- **Emergency stop:** A built-in panic shortcut (`⌃⌥⌘⎋` / shown in Settings → Hotkeys) immediately suspends all global input taps.
