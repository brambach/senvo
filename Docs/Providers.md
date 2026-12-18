# Optional cloud writers

Senvo can prepare a draft on the device without provider credentials. For a cloud draft, the UI should display the exact instruction and the target provider, then request permission for that draft. Words dictated by the user can contain sensitive information. Only approve instructions intended for the selected service.

ProviderHub accepts a single instruction. The wire format adds a fixed writing prompt and required protocol metadata. It never receives a thread, attachments, Gmail credentials, a voice profile, recipients or the microphone stream. It cannot invoke mail tools or send messages. Keep this boundary when adding features. A user needs a separate disclosure before any new category of data can leave the device.

## ChatGPT plan usage on macOS

For the selected mailbox choose **Continue with ChatGPT**, use the system browser, and separately grant plan usage. Select **ChatGPT** in **Draft with** to opt in. Eligible requests consume plan allowance or credits. [Manage usage in ChatGPT](https://chatgpt.com/settings/usage). Plan eligibility and available models can change. Senvo picks the first model listed for that account. This connection grants no access to ChatGPT conversations.

* Senvo uses the [open-source registration flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in). The app generates a random host UUID once. It binds a temporary listener to IPv4 loopback, performs PKCE in the browser and validates state, RS256 signature, issuer, audience, nonce, subject and grant. macOS App Sandbox must allow incoming and outgoing network connections. The listener closes after a callback, cancellation or a three-minute timeout.
* A Gmail mailbox has one ChatGPT registration slot. A normal sign-out clears tokens and remembers the previous issued client ID and subject for reauthorization. Choose **Disconnect and forget account** to erase the local registration and link a different ChatGPT identity. Check remote account access in ChatGPT settings if session revocation failed.
* [Responses requests](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) are streamed with storage disabled. A partial response never replaces the draft. No request is automatically retried. This setting does not guarantee zero retention at the provider.
* iPhone has no ChatGPT plan integration in this version. The macOS path depends on a loopback listener. Validate supported mobile redirection, client eligibility and App Review requirements before extending it.
* Before distribution, verify [current plan availability](https://developers.openai.com/siwc/quickstart), [required user experience](https://developers.openai.com/siwc/ui-ux-guidelines) and [session rules](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions). Paid or remotely hosted versions may require separate approval.

## Claude API on Mac and iPhone

Choose **Connect Claude API** for the selected mailbox, enter an Anthropic API key, and choose **Save key**. Select **Claude API** in **Draft with**. Requests are billed to that key. No key is built into the app. [Claude identity login](https://platform.claude.com/docs/en/manage-claude/oauth-apps/sign-in-with-claude) alone does not grant model access. The [Messages API](https://platform.claude.com/docs/en/api/messages/create) adapter uses Claude Haiku 4.5 with a 1,024-token response ceiling. If Anthropic retires that model, update the alias in ProviderWire.swift. Disconnecting removes the local key. Revoke the key in Anthropic Console to disable it elsewhere.

## Boundaries and release checks

* Credentials live in device-only Keychain entries scoped to the mailbox and provider. Senvo rejects HTTP redirects and serializes use per slot by refusing overlapping calls. The network session is ephemeral and avoids cookie and response caches.
* Test only with synthetic instructions until reviewing [Google Workspace data-use rules](https://developers.google.com/workspace/workspace-api-user-data-developer-policy), provider retention terms, applicable security assessment obligations and [App Review privacy guidance](https://developer.apple.com/app-store/review/guidelines/#privacy). Never use mailbox content for general model training.
* SwiftPM tests check request structure, consent scope validation, callback validation, identity claims, response parsing, refusals and truncation with synthetic fixtures. Apple-only code needs signed Xcode builds to verify Keychain writes, device access protections, signature validation, sandboxed loopback, callback receipt, token refresh, remote revocation and application cancellation. None of those integrations has been exercised against live accounts here.
* In a signed test build, try declined consent, wrong account, invalid scope, expired token, account switch during a request, revoked access, unsupported model, quota exhaustion and interrupted streaming. Verify the selected thread, existing draft and sender remain unchanged on every failure. Confirm that no content or secrets appear in console logs.
