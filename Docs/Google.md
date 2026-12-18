# Google account setup

The demo and the Swift package tests use fictional mail and need no Google project. Real Gmail access is a separate, explicit setup step. This package contains no registered Google client and no credentials.

## Private test build

1. Decide which signed bundle identifier you will use for the Mac and iPhone app. Use an identifier you control. Select your Apple development team in Xcode. The macOS sandbox already allows outgoing network connections. Use normal Apple signing with a private app Keychain access group.
2. Create an isolated development project in Google Cloud, enable the **Gmail API**, and configure Google Auth Platform branding and support contact. For more than one personal Gmail account, use **External → Testing** and add each test address under Audience. Up to 100 listed testers can authorize this configuration. With Gmail access, test grants and refresh tokens normally expire seven days after consent. Reconnect after expiry. Workspace Internal is restricted to one organization and can require its administrator's approval. Google's separate Personal mode is restricted to the single creator and cannot be converted to External. [Google audience rules](https://support.google.com/cloud/answer/15549945?hl=en)
3. Under Data Access, add only `https://www.googleapis.com/auth/gmail.modify`. This restricted scope permits reading, updating, drafting and sending. It is needed for actions such as changing read state or moving a thread out of the inbox. [Gmail scopes](https://developers.google.com/workspace/gmail/api/auth/scopes)
4. Under Clients, create an **iOS** OAuth client matching the exact app bundle ID. Google uses the iOS client type for both Apple platforms. If your targets have different bundle IDs, create a matching client per target and assign the settings separately. Use the public client ID and iOS URL scheme shown in the console. No web client secret, Google SDK, embedded browser or backend is needed for this flow. [Google’s Apple client configuration](https://developers.google.com/identity/sign-in/ios/start-integrating)
5. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig`. Uncomment and set the bundle identifier and both Google settings. The shared `Config/Senvo.xcconfig` includes this optional override in Debug and Release. Keep the local file private and out of source archives. The examples below are fictional.

| Setting | Example |
| --- | --- |
| `SENVO_GOOGLE_CLIENT_ID` | `123-synthetic.apps.googleusercontent.com` |
| `SENVO_GOOGLE_URL_SCHEME` | `com.googleusercontent.apps.123-synthetic` |

The built Info.plist must contain the client ID as `SenvoGoogleClientID` and the reversed scheme in a `CFBundleURLTypes` entry under `CFBundleURLSchemes`. The scheme field contains no colon or path. The app constructs a single-slash callback ending in `:/oauth2redirect`. If settings are missing or inconsistent the app treats Gmail as unconfigured. Keep development settings local. Never paste access tokens or refresh tokens into project settings or a bug report.

## What happens on the device

- Only the explicit connect action starts an Apple system authentication session. A fresh 32-byte verifier and separate random state are generated per request. Senvo uses PKCE S256, validates the exact callback destination and state, and exchanges the code directly with Google. The exchange and refresh endpoints reject redirects. [Native OAuth flow](https://developers.google.com/identity/protocols/oauth2/native-app)
- The primary address comes from [Gmail users.getProfile](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users/getProfile). Every refresh checks the profile again before caching access. The account and OAuth client must match the stored grant.
- Access tokens remain in memory. Refresh tokens are stored as private, non-synchronizing Keychain items accessible only while the device is unlocked, with the OAuth client ID recorded alongside the token. The app never sends Google credentials to an AI provider.
- Disconnect deletes the local Keychain entry and invalidates in-memory access. It does not revoke a Google-side grant that other devices may still use. To revoke the grant, remove the app under [Google Account connections](https://myaccount.google.com/connections).

## Device checks still required

Use dedicated test accounts and synthetic messages, not a primary mailbox, for the first integration run.

- Verify the unconfigured app displays its demo and opens no sign-in window on launch. Confirm cancellation, denied access, and offline failures never create a mailbox.
- Sign into two listed test accounts. Verify addresses against Gmail. Restart, refresh and check that each account uses its own Keychain item. Lock the device, unlock, and retry. Test after revoking a grant.
- Verify callback on iPhone and Mac with signed builds. Check the built Info.plist and app entitlements when diagnosing callback or Keychain errors.
- Disconnect during a refresh, confirm the local grant is gone after restart, and verify the other account still works. Test duplicate sign-in handling and account switching before any live send.

## Distribution

Google's restricted-scope verification and Apple review are separate release requirements. Plan for verification before distributing to arbitrary Google accounts. Accessing restricted Gmail data through third-party servers can require an annual independent security assessment. Keep Gmail content on device pending a review of provider data flows, disclosures, consent and retention. Google prohibits using transferred Workspace data to train general models. See [Google’s restricted-scope verification requirements](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification) and [Workspace API user data policy](https://developers.google.com/workspace/workspace-api-user-data-developer-policy).
