# Contributing

Contributions, bug reports, and new translations are welcome.

## Requirements

- macOS 15+ (Apple silicon or Intel)
- Xcode with Swift 6 support
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Getting Started

```bash
git clone https://github.com/abduqodir-swe/my-mac-perfection.git
cd my-mac-perfection
scripts/build.sh run
```

To run the unit test suite for `MMPKit`:

```bash
swift test --package-path Packages/MMPKit
```

## Architecture Notes

- `Packages/MMPKit` contains `Core` and one target per module (`Notch`, `Clipboard`, `MacFixes`, `Windows`, `Capture`, `Cleaner`, `Launcher`, `MacSystem`, `Input`). Modules depend only on `Core` and never import each other.
- `App/` wires the menu bar, Settings window, onboarding, Sparkle updater, and localization catalog.
- Every main-actor class without its own `deinit` needs `nonisolated deinit {}`: before macOS 26.4 the implicit isolated one crashes the app ([swift#88036](https://github.com/swiftlang/swift/issues/88036)). `scripts/check-deinit.sh <path to .app>` finds the missing ones.
- Never reference third-party competitor app names in UI copy, code comments, docs, or commit messages — describe behaviors directly.

## Translations

Russian is the source language in `App/Resources/Localizable.xcstrings`, and English translations live in `scripts/l10n/en/*.json`.

Before opening a pull request that adds or edits user-visible text:

1. Follow `scripts/l10n/RULES.md` and `scripts/l10n/TRANSLATE.md`.
2. Build the app, run `scripts/l10n/sync.sh`, add English translations, and run `python3 scripts/l10n/apply.py`.
3. Verify `python3 scripts/l10n/missing.py --check` passes.
