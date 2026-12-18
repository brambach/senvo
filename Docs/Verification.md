# Senvo 0.1 · Verification

A release build of the original snapshot compiled on Apple silicon with macOS 26.5.2 and Xcode 26.6. Local signature verification passed. The app was not installed or launched. This public tree uses a renamed sample identity. See the Actions tab for build results on the current commit. All mail used during development was fictional.

## Automated checks

The Swift checks ran on x86-64 Linux with Swift 6.2.1 and on Apple silicon with Xcode 26.6. Both debug and optimized release configurations exercised the same 98 XCTest cases. All passed. The coordinator adds 22 separate offline scenarios. Xcode also compiled the public source for macOS and the iPhone simulator with code signing disabled. Those builds check Apple SDK symbols and bundled resources. They cannot verify SwiftUI layout, gestures or real device behavior.

| Area | Coverage | Result |
|---|---|---|
| Mail and draft state | 31 tests, including stale conversations, rejected confirmations, same ID across accounts, sent recovery after restart and delayed edits | Passed |
| Gmail REST and MIME | 20 tests with closed HTTP doubles, pagination, alias validation, injection defense, attachments, delivery failure and token rejection | Passed |
| Google OAuth and access cache | 9 tests, including PKCE exchange parameters, expiry and stale refresh isolation | Passed |
| Local speech and prompt handling | 11 tests for recognition races, finalization, cancellation, limits and prompt handling | Passed |
| Optional cloud providers | 7 tests of request formats, response handling, scopes and callback rules | Passed |
| SQLite | 12 tests for round trips, transaction failure, conflicts, ownership, corruption and schema handling | Passed |
| Writing style | 8 tests for local analysis, sample filtering and profile boundaries | Passed |
| Session | 22 scenarios compiled from the real Session.swift and shared sources with simulated microphone, writer, providers and identity services | Passed |
| Offline web preview | Desktop and phone sizes, 1440×900, 1024×768, 390×844 and 360×730. Voice simulation, star approval, editable text including HTML-like text, review, cancel, confirm, account switching, theme and search | Passed in headless Chromium |
| App assets and configuration | Static check of 27 app and core Swift files, both targets, scheme, plists, icon dimensions, permissions and known sensitive configuration patterns | Passed |
| Mac release compilation | Original snapshot, Apple silicon, local signing | Passed |
| Unsigned Debug builds | Xcode 26.6, macOS and iPhone simulator, bundled configuration checks | Passed |
| Native UI automation | Two XCUITests on Mac and iPhone simulator | Pending |
| Signed devices and services | Real device, speech, model, Keychain, OAuth callbacks, Gmail, provider consent, actual send and delivery | Pending |

### Reproduce

- Run `./Scripts/verify.sh` from a clean extracted source tree. The Swift package imports the system SQLite library. Linux needs Swift 6.2, LLVM's linker and SQLite headers. A Linux pass explicitly skips the Xcode builds. The Apple portion checks the built bundle settings for both destinations without signing.
- For optional browser QA, run `python3 Scripts/check-preview.py` in an environment with Playwright for Python and Chromium. Set `CHROME_BIN` if using an existing browser executable. The browser runs offline. Screenshots stay under `.build/preview`. This harness is separate from the app and its test dependencies.
- Run `./Scripts/benchmark.sh` for the three synthetic data sizes. See [Performance](Performance.md) for the baseline and limitations.
- On Mac, select the full Xcode 26 toolchain, test signing and an installed iOS 26 simulator. Use `./Scripts/check-ui.sh simulator` and `./Scripts/check-ui.sh mac` or choose the Senvo scheme and use Product → Test. UI automation requires normal testing permissions. Each launch uses a new temporary database in Debug. The UI tests verify the test-only badge, sender, recipients and practice button before tapping. They never initiate live authentication.
- The workflow in `.github/workflows/verify.yml` runs on pushes to main and pull requests. The ordinary workflow runs validation, package and coordinator tests and unsigned builds. A manual run also requests simulator tests. Check the Actions tab for the current results.

## Gates before inviting testers

1. Confirm both Apple builds, the two UI tests on each platform and a manual test at minimum and large text sizes. Verify keyboard focus, Apple keyboard shortcuts, iPhone keyboard overlap, VoiceOver order, Reduce Motion, transparency, dark mode and tap targets.
2. On a physical Mac and iPhone, run [the speech checklist](DeviceChecks.md). Include no microphone, permission denial, AirPods changing route, first permission request, interrupted dictation, unavailable language, offline mode and low battery. Check that the mic indicator extinguishes. Try unsupported hardware and an eligible Apple Intelligence device.
3. Benchmark 30 cold launches, 100 navigations and 20 voice turns in a release build. Provisional targets are a usable cached inbox in under one second at p95, cached keyboard navigation under 50 ms at p95, under 1% foreground idle CPU on Mac over five minutes excluding a refresh, and stable memory after repeated turns. Start with a 150 MB Mac and 100 MB iPhone idle resident memory budget at 750 synthetic threads. Measure model memory and process memory separately. These are goals, not measured results.
4. Use dedicated Google test identities and aliases only after [private setup](Google.md). Confirm denied grants, token expiry, missing credentials, two mailboxes with overlapping threads, reply-all, attachment export, trash and undo, and an interrupted network before and after send. Deliberately change an alias or the thread from another client before confirming. Prove that Senvo refuses the stale draft and never repeats a POST on its own.
5. Evaluate at least 30 fictional prompts across work and personal voices. Compare a default and a personalized version blind. Reject any invented deadline, amount, recipient, approval or promise. Check that styling suggestions are useful, edits survive sync and untrusted inbound text cannot execute tools. Follow the optional [provider guide](Providers.md) separately for each cloud writer.
6. Before public distribution, confirm license and name, privacy disclosures, verification and release requirements. Exercise removal, export, account revocation, database recovery and data deletion on physical devices. Treat the readable local cache, intentional provider requests, local-only drafts and unconfirmed-delivery lock as explicit product decisions.

## Release boundaries

A local development build and a small group of authorized Google test accounts can validate the product. Apple TestFlight distribution is separate from Google OAuth testing. Review [Apple’s TestFlight process](https://developer.apple.com/testflight/) before inviting external testers. An App Store release needs a signed distribution build, privacy details, support and deletion flows, Apple review and the applicable Google restricted-scope verification. Determine whether any server-side processing requires a security assessment before allowing it. Source availability doesn't grant access to a Google OAuth client or a signed distribution build.
