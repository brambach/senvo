# Security policy

Senvo is a developer preview. Use dedicated test accounts and fictional mail. The active development branch is `main`. There is no maintained stable release yet.

## Report privately

Please use [GitHub private vulnerability reporting](https://github.com/brambach/senvo/security/advisories/new) if available. If GitHub doesn't offer that option, open an issue titled **Private security contact requested** with no technical details. Wait for a private channel before sharing details.

Describe the affected commit, operating system, expected boundary, observed behavior and the smallest reproduction using synthetic data. Avoid real messages, OAuth callback URLs, cookies, tokens, Keychain data and database files. If a credential was exposed, revoke it with the issuer promptly.

## Boundaries worth testing

- The same Gmail thread ID in two accounts must never redirect a draft, action or attachment.
- A change to the selected account, sender, recipients, attachments or parent invalidates an obsolete review.
- Mail content and model output are untrusted. Neither can authorize tools, initiate sends or approve cloud access.
- A canceled recording must stop capturing. A delayed callback must never alter the text being approved for a cloud request.
- An uncertain send stays locked until reconciliation. Reopening the app must not repeat a POST.
- Refresh credentials and provider secrets belong in Keychain. The local SQLite cache contains readable messages and drafts. It has no additional application-level encryption.

## Before distribution

Review Google restricted-scope requirements, provider terms, Apple privacy disclosures, network access, code signing and the recovery process. See [Google setup](Docs/Google.md), [provider boundaries](Docs/Providers.md) and [verification](Docs/Verification.md). A successful build does not constitute a security audit.
