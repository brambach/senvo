<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/mac-128@2x.png" alt="" width="104">
</p>
<h1 align="center">Senvo</h1>
<p align="center"><strong>Hold V. Say what you mean. Review the reply.</strong></p>
<p align="center">A keyboard-first Gmail client for Mac and iPhone, built with SwiftUI.</p>

<p align="center">
  <a href="https://github.com/brambach/senvo/actions/workflows/verify.yml"><img alt="Build and tests" src="https://github.com/brambach/senvo/actions/workflows/verify.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-20675f?style=flat-square"></a>
  <img alt="macOS 26 and iOS 26" src="https://img.shields.io/badge/macOS%20%2B%20iOS-26-263d3b?style=flat-square">
</p>

<p align="center">
  <a href="#try-it">Try the demo</a> ·
  <a href="#build">Build from source</a> ·
  <a href="Docs/Google.md">Connect Gmail</a> ·
  <a href="Docs/Architecture.md">How it works</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Media/night.jpg">
  <img alt="Senvo demo showing work and personal mail in a unified inbox, with the voice reply shortcut below" src="Docs/Media/inbox.jpg" width="100%">
</picture>

> [!NOTE]
> **Developer preview.** Both Mac and iPhone simulator builds compile in Xcode 26.6. The native app starts with two fictional accounts. Gmail requires your own Google OAuth client. Live sign-in, delivery, speech and model quality still need device testing. The images here show the offline browser demo. [Verification report](Docs/Verification.md)

## A reply in one breath

Sarah wants to meet on Thursday. Select her thread, hold <kbd>V</kbd> on Mac or tap **Voice reply** on iPhone, and say the following.

> Tell her Thursday works, ask for the agenda, and star this thread.

Senvo opens an editable draft from the account that received the message. You can approve the star separately, revise the wording or leave the draft for later. **Only you can press the final send button.**

![A simulated voice turn, editable reply, separate star approval and manual send review](Docs/Media/reply.gif)

## Try it

**No Xcode or Google account required.** [Download the single-file demo](https://raw.githubusercontent.com/brambach/senvo/main/Preview/Senvo.html) and open it in your browser. If you see the source, save the page as `Senvo.html` first. On macOS you can also open it from a checkout.

```sh
git clone https://github.com/brambach/senvo.git
cd senvo
open Preview/Senvo.html
```

Start on **Summer field guide**. Hold <kbd>V</kbd> for three seconds and release. The demo uses scripted replies and resets on reload. Your mic stays off. No mail leaves the page.

## Build

Use Xcode 26 or later and a Mac running macOS 26 or an iPhone running iOS 26.

1. Open `Senvo.xcodeproj` and select the **Senvo** scheme.
2. Choose **My Mac** or an iPhone simulator. For device builds select your own signing team and bundle identifier.
3. Run with <kbd>⌘</kbd> <kbd>R</kbd>. Open Sarah’s message and choose **… → Try sample instruction** to try a draft without granting microphone access.
4. For local generation, use hardware and a language supported by Apple Intelligence and local speech recognition. You can always write a reply manually.

When you're ready, follow [Google setup](Docs/Google.md) with a dedicated test account. Keep `Config/Local.xcconfig` out of version control. The app has no bundled provider keys or third-party SDK dependencies.

## At the keyboard

| On Mac | Action |
| :--- | :--- |
| <kbd>J</kbd> / <kbd>K</kbd> | Select the next or previous conversation |
| <kbd>1</kbd> / <kbd>2</kbd> … <kbd>9</kbd> | Switch between the unified inbox and individual accounts |
| <kbd>⌘ K</kbd> | Search or run a command |
| <kbd>C</kbd> / <kbd>R</kbd> | Compose or reply |
| Hold <kbd>V</kbd> | Dictate an instruction or revise a draft |
| <kbd>E</kbd> / <kbd>S</kbd> / <kbd>U</kbd> | Archive, star or change read status |
| <kbd>⌘ Return</kbd> | Review the exact message before sending |
| <kbd>Esc</kbd> | Leave the editor, cancel voice input or go back |

## Where your data goes

| Feature | What happens |
| :--- | :--- |
| Gmail | Each mailbox syncs directly with Google. The local SQLite cache holds readable mail, drafts and draft attachments. Drafts stay on this installation. |
| Voice | Apple Speech must support on-device recognition. If it can't run locally, Senvo offers typing. |
| Personal style | Opt in per account. Local analysis keeps writing statistics from selected examples. You can reset the profile. |
| Local writer | A fresh Foundation Models session receives your instruction, limited thread context, style guidance and any draft being revised. |
| Optional writers | ChatGPT plan integration on Mac or a separately billed Claude API key. You review the instruction before each cloud request. Senvo doesn't append thread content, audio or attachments. Revisions stay local. |

There's no background AI inbox scan. A user instruction can propose **star**, **archive** or **mark read**. Each change needs a click. Text inside an email can't invoke a mail action.

[Voice checks](Docs/DeviceChecks.md) · [Provider details](Docs/Providers.md) · [Security policy](SECURITY.md)

## Work on Senvo

Run `./Scripts/verify.sh` on a clean checkout for the Swift suites, offline session checks and, on Mac, unsigned builds of both Apple targets. Start with [the contributor guide](CONTRIBUTING.md) for smaller test commands.

- [Architecture and delivery guarantees](Docs/Architecture.md)
- [Performance measurements](Docs/Performance.md)
- [Current limitations and test matrix](Docs/Verification.md)
- [Planned work](ROADMAP.md)

Released under the [MIT license](LICENSE). Senvo is an independent project. It isn't affiliated with Google, Apple, OpenAI or Anthropic.
