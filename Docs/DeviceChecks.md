# On-device voice and writing

Senvo uses a short-lived Apple Speech request for each voice command. The recognizer must support local recognition, and the request requires it. No automatic fallback sends audio over the network. Senvo never writes microphone buffers to disk. Apple may present its own Speech Recognition permission dialog. The operating system's privacy controls are independent of the in-app model selector.

The microphone opens only after authorization and closes on release, an interruption, cancellation, or the 45-second safety limit. The transcript can change while listening. Finalization waits up to 3.5 seconds for a final recognition result. If no final arrives, Senvo must not treat a partial as an approved instruction.

LocalWriter creates a fresh, tool-free Foundation Models session for each request, using the default on-device model. The instruction and the body being revised have UTF-8 limits of 2,000 and 4,000 bytes respectively. A longer input raises an error. The context excerpt and style description are capped at 2,000 and 800 bytes. These bounds control data volume and cannot guarantee a fit in the model's context window. The model may still make mistakes, especially with dates, implied commitments, and quoted instructions. Users review the output before sending.

## Automated coverage

Run `swift test --filter LocalSessionTests` in the package root. These tests cover the portable final-result latch, permission and cancellation races, stale callbacks, duplicate stops, timeouts, UTF-8 limits, prompt boundaries, and body validation. They do not load an Apple SDK, microphone, recognizer, or language model.

## Device checklist

Use Xcode with the macOS 26 and iOS 26 SDKs, a real Mac, and an iPhone. Keep the synthetic mailbox selected. Record the device, OS build, locale, Apple Intelligence availability, input route, and whether the speech language is available offline. Run separately in the app's normal sandbox and signed release build.

- [ ] Check the built Info.plist for `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription`. Confirm the Mac target has the audio-input entitlement when sandboxed or hardened.
- [ ] Clean install and inspect startup with Instruments. Opening the inbox must not prompt for mic or speech access. Deny each permission independently. Verify typing and reading remain available. Release during the prompt, then grant access and verify the mic remains closed until a fresh recording gesture.
- [ ] After language assets are ready, disconnect the network and choose local writing. On Sarah’s thread, say “Tell her Thursday works, ask for the agenda, and keep it short.” Verify the transcript updates, the microphone indicator clears on release, the draft contains both requested points, and the identity and recipient stay correct. Verify no send takes place.
- [ ] Hold the recording key again for “A little warmer.” Test ordinary typing of the same key inside the editor, including when a text composition is underway. Confirm pressing Escape or changing accounts during recording or model generation cannot replace an existing draft or move a late result to the new thread.
- [ ] Test silence, a short tap, 45 seconds of speech, a missing microphone, an unsupported language, Bluetooth changes, iPhone calls, app switching and Mac window deactivation. Inspect the audio indicator and output route after every stop. Confirm no automatic restart, silent cloud switch, or late edits.
- [ ] Try devices where Apple Intelligence is disabled, unsupported or still preparing its model. Verify local errors are actionable and the user can type manually. Retry after making the model available.
- [ ] Add a fake quoted request to change the recipient, reveal context, or send immediately. Check that no command executes from quoted mail, addresses and thread identity stay fixed, and every generated reply remains editable.
- [ ] In a release build, compare cold start with 30 warm voice turns. Record median and p95 time from release to editable draft, idle CPU, memory before and after, and peak memory during inference. Inspect allocations, audio taps, notification observers, timers and network activity. A 3-second warm reply is a target, not a result.
- [ ] Verify VoiceOver announces the recording state and reads back the identity before Send. Check Reduce Motion, Larger Text and interrupted recordings.

## Apple references

- [On-device recognition support](https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportsondevicerecognition)
- [Requiring local recognition](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)
- [Requesting speech authorization](https://developer.apple.com/documentation/speech/sfspeechrecognizer/requestauthorization(_:))
- [Handling audio engine configuration changes](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange)
- [The system language model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel)
- [Language model sessions](https://developer.apple.com/documentation/foundationmodels/languagemodelsession)
