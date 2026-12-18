# How a reply travels through Senvo

The SwiftUI app and Swift package share the files in `Sources/SenvoCore/`. Xcode includes those files directly. SwiftPM builds them as a library so the account and delivery logic can be tested without Apple frameworks.

```mermaid
flowchart TD
    View["Mac window or iPhone view"] --> Session["Session · input and consent"]
    Session --> Desk["Desk · mail state"]
    Desk <--> DB[("SQLite · local drafts and cache")]
    Desk <-->|"Scoped requests"| Gmail["Gmail REST API"]
    Session --> Speech["Apple Speech · local only"]
    Speech -->|Final transcript| Session
    Session --> Local["Foundation Models"]
    Session -->|Approved instruction only| Cloud["Optional cloud writer"]
    Local --> Draft["Editable draft"]
    Cloud --> Draft
    Draft --> Review["User reviews exact draft"]
    Review -->|Manual confirmation| Desk
```

## Account and draft identity

A thread key combines the account and Gmail thread ID. Two inboxes may contain the same raw ID. A draft records the sending mailbox, From address, recipients, parent message, references and attachments. Reply-all removes owned addresses and duplicates. Ambiguous aliases require a choice.

A voice turn takes a snapshot of the draft and parent. The coordinator rejects stale callbacks. Even a final transcript cannot commit text into a different draft. A new message can invalidate the reply. The user may update the parent and review the unchanged recipients or continue separately if the parent disappeared.

## Capture and consent

Apple Speech receives audio only during a user-initiated turn. Local rewriting uses bounded context and per-account style guidance. A fresh writing session has no mail tools. A cloud request can carry the approved instruction and fixed protocol information. Revisions stay local. See [the provider contract](Providers.md).

A narrow set of phrases in the user's instruction can propose star, archive and mark-read. The app checks the selected thread and requires an explicit decision for each change. Model output is only draft text.

## Sync and storage

The native app fetches 40 recent inbox threads per real account, then reads incremental Gmail history. Expired cursors trigger a bounded refresh. The usual cache holds 250 threads per mailbox plus pinned, drafted and explicitly searched items. Older mail can be searched in Gmail, up to 25 matches per mailbox. Non-inbox folders start with cached results. Active foreground refreshes are spaced about two minutes apart.

SQLite stores account settings, threads and drafts in a local database. Saves are serialized and check the snapshot revision. Drafts are specific to that installation. Credentials use the Apple Keychain. See [performance notes](Performance.md) before changing cache size.

## Send and recovery

1. The user inspects the exact draft and presses the final confirmation button.
2. The app validates the draft against current state, then records a pending delivery before making a live send request.
3. The Gmail client checks the verified From identity, subject and current parent before posting MIME.
4. A confirmed send retires the local draft. An ambiguous transport failure leaves the draft locked.
5. **Check Sent** searches for the stable outgoing Message-ID. An empty result is inconclusive. Senvo won't automatically retry a send.

The app cannot guarantee exactly-once delivery across network failures. Never interpret an empty search as proof a request failed.

## Test seams

`Tests/SenvoCoreTests` injects synthetic HTTP responses. `Scripts/SessionChecks` compiles the production coordinator with offline doubles. `UITests` uses a fresh Debug-only database for each launch. The browser demo shares the sample story but does not run Swift.
