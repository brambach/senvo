# Roadmap

This is a list of engineering priorities. There are no promised ship dates.

## 1. Prove the reply flow on hardware

- [ ] Run both native UI tests on Mac and an iOS 26 simulator. Check keyboard focus and VoiceOver on the smallest supported layout.
- [ ] Test microphone permission, cancellation and changing audio routes on a physical Mac and iPhone. Confirm that unsupported languages offer a typed fallback.
- [ ] Compare personalized and default drafts on a fixed set of fictional prompts. Flag every changed date, invented promise and missing request.

## 2. Test the Gmail boundary

- [ ] Verify OAuth, Keychain refresh, revoked grants and account removal with two dedicated test identities.
- [ ] Exercise aliases, reply-all, changed threads, large attachments, and connection loss on both sides of a send. Verify no duplicate delivery.
- [ ] Document provider eligibility and data retention before enabling any broader cloud context.

## 3. Measure and improve

- [ ] Profile startup, memory, idle CPU and repeated voice turns using Instruments on both platforms.
- [ ] Measure heavy multi-message threads and attachment-rich drafts. Evaluate indexed search before increasing the cache limit.
- [ ] Improve offline recovery and surface draft storage limits before wider testing.

## 4. Prepare for distribution

- [ ] Complete the security and privacy review, determine applicable Google verification obligations and review the working name and bundle identifier.
- [ ] Validate signing, notarization, update strategy and any TestFlight or App Store requirements.

Automatic sending and background AI scans are out of scope. See [verification](Docs/Verification.md) for pass criteria.
