# MacEmailApp

MacEmailApp is an early-stage, source-build Gmail client for macOS 26, written in SwiftUI. It supports threaded mail, Gmail labels and filters, local rules, compose and send, incremental sync, and privacy-focused message rendering.

> [!IMPORTANT]
> This repository currently builds a Swift Package Manager development executable. It does not yet include a signed, notarized `.app` target or a turnkey distribution workflow.

## Implemented features

- Browser-based Google OAuth through AppAuth, using PKCE, state validation, and a loopback callback.
- Account-scoped SwiftData records and an account picker for records already present in the local store.
- Focused, All Mail, Inbox, Starred, Sent, Drafts, Trash, Spam, and custom-label views.
- A 30-day initial metadata sync followed by Gmail history-based incremental sync.
- Thread actions for archive, trash, read state, stars, spam, and labels.
- Ordered local rules and compatible server-side Gmail filters.
- Plain-text compose with attachments, Gmail draft autosave, and sending through the Gmail API.
- A nonpersistent message web view with JavaScript, forms, frames, and automatic remote-image loading disabled.
- macOS notifications when the executable is packaged and signed as an application bundle.

## Requirements

- macOS 26 or later.
- A Swift 6.3 toolchain. This checkout is tested with Apple Swift 6.3.3.
- Xcode with the macOS 26 SDK if you want to edit in Xcode or create an app bundle.
- A Google Cloud project and a Gmail account for development.

Swift Package Manager resolves AppAuth from `Package.swift`; `Package.resolved` pins the tested revision.

## Google OAuth setup

1. Create or select a Google Cloud project and enable the Gmail API.
2. Configure the Google Auth Platform audience. For an External app in Testing, add each Gmail account as a test user.
3. Add the two scopes used by the app:
   - `https://www.googleapis.com/auth/gmail.modify`
   - `https://www.googleapis.com/auth/gmail.settings.basic`
4. Create an OAuth client with application type **Desktop app**.
5. From the repository root, create the ignored local configuration:

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   chmod 600 Config/Local.xcconfig
   ```

6. Put the Desktop client ID in `Config/Local.xcconfig`. The client secret is optional for Google's installed-app flow; leave it blank unless your OAuth client requires it.

`Config/Local.xcconfig` is a development runtime configuration file. The app looks for it relative to the process working directory, so run the executable from the repository root. The same values can instead be supplied through these environment variables:

- `MACEMAILAPP_GOOGLE_CLIENT_ID`
- `MACEMAILAPP_GOOGLE_CLIENT_SECRET`

A future app-bundle target can supply `GOOGLE_OAUTH_CLIENT_ID` and `GOOGLE_OAUTH_CLIENT_SECRET` as Info.plist values through an untracked build configuration.

Google treats installed applications as unable to keep a client secret confidential. Never commit either OAuth value, and never paste tokens or credentials into issues, logs, screenshots, or release artifacts. Testing-mode authorizations for these scopes expire after seven days, including refresh tokens; reconnect the account when that happens. See Google's [installed-app OAuth guide](https://developers.google.com/identity/protocols/oauth2/native-app) and [app-audience documentation](https://support.google.com/cloud/answer/15549945).

## Build, test, and run

Run the unit tests:

```sh
swift test
```

Launch the development executable from the repository root:

```sh
swift run MacEmailApp
```

You can also open `Package.swift` in Xcode. The current SwiftPM product is a bare executable rather than a macOS `.app`; it is not automatically sandboxed, and notifications are intentionally disabled in that mode because UserNotifications requires an application bundle.

## Security and privacy

### Credentials and repository hygiene

- AppAuth authorization state, including refresh tokens, is archived in the macOS Keychain with device-only accessibility.
- `Config/Local.xcconfig`, downloaded Google client files, `.env` files, signing keys, mail databases, logs, build products, and Xcode user state are ignored by Git.
- CI runs unit tests and a full-history Gitleaks scan. GitHub Actions are pinned to immutable revisions with read-only repository permissions, and Dependabot monitors Swift and Actions dependencies.
- Do not force-add ignored credential files. Before committing, confirm that `git check-ignore -v Config/Local.xcconfig` reports the repository's `.gitignore` rule.

### Local Gmail data

SwiftData stores account addresses, labels, subjects, senders, snippets, opened message bodies, draft text, rules, notification identifiers, and trusted-sender preferences on this Mac. This store is not encrypted by the application; it relies on macOS account permissions and disk protection such as FileVault. Expired cached threads now remove their associated message bodies and attachment metadata, but there is not yet an in-app account-removal or clear-cache workflow.

The project has no analytics service or application backend. OAuth and Gmail API traffic goes directly to Google. Loading a remote image contacts the sender's HTTPS host and can reveal your IP address and access time.

### Message rendering and external content

- Message HTML is rendered in a nonpersistent `WKWebView` with JavaScript disabled and a restrictive Content Security Policy.
- Scripts, frames, forms, embedded objects, media, connections, and remote images are blocked by default.
- Choosing **Load Images** permits HTTPS image requests for that conversation. **Always Allow** persists a preference based on the message's `From` address; that address is not a cryptographic identity guarantee.
- Activated `http`, `https`, and `mailto` links open externally. Other schemes and unexpected in-web-view navigations are blocked.
- A bundled build's notifications include the sender and subject. Their lock-screen visibility follows the user's macOS notification-preview settings.

### App bundle hardening

`MacEmailApp.entitlements` is a starting point for a future signed target. It enables App Sandbox, outbound Gmail access, the local OAuth listener, and read-only access to user-selected attachments. SwiftPM does not apply that file automatically. A release target should explicitly enable the Hardened Runtime, reference the entitlements file, inject OAuth configuration without committing it, sign the app, and be notarized.

## Architecture

- **SwiftUI and SwiftData** provide the interface and account-scoped local cache.
- **AuthStore and AppAuth** handle OAuth discovery, PKCE authorization, refresh, and Keychain persistence.
- **GmailAPI** is a typed Gmail REST client using an ephemeral, non-caching URL session.
- **SyncCoordinator** performs the initial metadata sync, Gmail history updates, on-demand message-body loading, and cache eviction.
- **RuleEngine** applies ordered local rules and translates compatible definitions into Gmail filters.
- **MessageRenderer** extracts message bodies and applies the web-view content policy.
- **DraftService** creates base64url MIME messages for Gmail drafts and sending.

## Current limitations

- A fresh install can connect one Google account. Add-account, remove-account, token-revocation, and unified-inbox flows are not complete.
- Submitted searches query Gmail, but displayed results are still intersected with a literal local subject, sender, or snippet match. Advanced Gmail operators and body-only matches can therefore be hidden.
- Reply and Forward currently open a blank compose sheet instead of prefilling message content.
- Drafts autosave to Gmail, but there is no UI for reopening a saved draft. Adding or removing an attachment does not itself trigger autosave.
- Persistent remote-image trust is based on the raw sender address; use per-conversation **Load Images** for a stricter privacy posture.
- The app does not provide rich-text compose, scheduled send, end-to-end encryption, permanent deletion, non-Gmail accounts, or a full offline mailbox.
- A production `.app` target, release signing, notarization, privacy policy, and distribution workflow are not included.

## Google distribution requirements

Both requested Gmail scopes are classified as restricted. Personal, testing, staging, and some internal-use projects can be exempt from OAuth verification, while broader public distribution may require verification. Google determines whether a security assessment is required; storing or transmitting restricted-scope data on servers triggers additional requirements. Review Google's current [Gmail scope classifications](https://developers.google.com/workspace/gmail/api/auth/scopes) and [verification exemptions](https://support.google.com/cloud/answer/13464323) before distributing a shared build.

This repository is intended for source builds in which each builder supplies their own OAuth client. Do not publish a shared OAuth client until its consent screen, privacy disclosures, and verification status are appropriate for the intended audience.

## License

MacEmailApp is licensed under the GNU General Public License version 3 only (`GPL-3.0-only`). See `LICENSE`.
