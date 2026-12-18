# Contributing to Senvo

The fastest first change is a regression test using invented mail. No Google account or provider subscription is needed.

## Pick a path

| Change | Start here | Run |
|---|---|---|
| Reply addressing, keyboard selection, stale drafts | `Sources/SenvoCore/Desk.swift`, `Rules.swift` | `swift test --filter DeskTests` |
| Gmail transport and MIME | `GmailClient.swift`, `GmailMIME.swift` | `swift test --filter GmailTests` |
| Local storage | `Storage.swift` | `swift test --filter StorageTests` |
| Speech and model boundaries | `App/Session.swift`, `LocalSession.swift`, `Style.swift` | `./Scripts/SessionChecks/run.sh` |
| Mac and iPhone controls | `App/Inbox.swift`, `Conversation.swift`, `Composer.swift` | `./Scripts/check-ui.sh mac` or `./Scripts/check-ui.sh simulator` |
| Web demo | `Preview/Senvo.html` | `python3 Scripts/check-preview.py` |

Core files in the table live under `Sources/SenvoCore/`. SwiftPM uses the same sources as the Xcode app. The web demo is separate.

## Local setup

Use Xcode 26 on macOS 26 for Apple builds. For shared logic on Linux use Swift 6.2, SQLite development headers, Python 3 and the LLVM linker. The full `./Scripts/verify.sh` command expects a clean checkout. It intentionally fails when it finds a private client configuration. Keep a separate checkout for real account experiments.

The optional browser checks require Python Playwright and Chromium. Set `CHROME_BIN` to an existing executable to select a browser. Run `python3 Scripts/capture-preview.py` with FFmpeg available to regenerate the light and dark captures and animated walkthrough. Review the files in `Docs/Media/` before committing.

## Before opening a pull request

1. Describe the specific user action and expected result. Keep changes focused. Reproduce a bug in a test first if possible.
2. Use synthetic messages with reserved addresses such as `jamie@home.example`. Never paste an actual message, inbox screenshot, raw MIME, access token or callback URL into an issue.
3. Test the relevant path and list anything you couldn't run. For UI changes include light and dark captures using sample accounts, plus keyboard and VoiceOver notes.
4. Keep cloud requests opt-in. Preserve account isolation, manual confirmation and uncertain-delivery recovery. Document any change to the data leaving a device.
5. Submit the pull request against `main`. Contributions are covered by the project's MIT license.

Use [the security policy](SECURITY.md) for anything involving possible exposure of mail or credentials.
