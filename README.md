# microfeed for Apple

A SwiftUI client for [microfeed](https://www.microfeed.org/) on iPhone and iPad.
Connect to a self-hosted site to read and search saved items offline, edit
posts, and share links from other apps. Each site has its own local content,
tag filters, and reading history.

The app requires iOS or iPadOS 18 or later. This repository also contains
`MicrofeedCore`, a Swift package for iOS 17 and macOS 14 or later. There are
no third-party Swift package dependencies.

## Try it in Simulator

Use a Mac with Xcode and an installed iOS simulator runtime. The simulator
build was checked with Xcode 27.3 and a simulated iPhone 17 Pro running
iOS 26.5.

1. Open `Microfeed.xcodeproj` and select the **Microfeed Dev** scheme.
2. Select an iPhone simulator. Use a fresh simulator for the demo to keep
   sample data and settings separate from your own.
3. For a demo without a server or credentials, open **Product → Scheme →
   Edit Scheme → Run → Arguments** and add `--ui-fixtures` under **Arguments
   Passed On Launch**. To simulate being offline, also add `--ui-offline`.
4. Run the app. Explore Feed, Search, Random, and Settings using the sample
   items. The demo uses an in-memory mirror. Online saves require a real site.

Remove the demo arguments and relaunch before connecting to your own site.
Keep simulator signing enabled so Keychain has an app identity.

## Connect a site

Use an up-to-date [microfeed server](https://github.com/microfeed/microfeed).
Enable **API access** and **built-in login** on the instance. Paste its HTTPS
address or a link to a page on that site. The app extracts the site origin.
Sign in through the system browser and approve the requested permissions.
You don't need to create an API key.

The server supplies the public OAuth client registration `microfeed-apple`
and callback `org.microfeed.apple:/oauth/callback`. The app uses PKCE S256.
See [the server's client setup guide](https://github.com/microfeed/microfeed/blob/main/docs/api/local-clients.md)
for discovery, permissions, and sync requirements.

### Optional local server

For development, create a disposable instance in a separate checkout of the
[server repository](https://github.com/microfeed/microfeed). Follow its
[development instructions](https://github.com/microfeed/microfeed/blob/main/CONTRIBUTING.md#set-up-local-development)
for Node.js and Corepack. In the **server** directory, run

```sh
corepack enable
yarn install --immutable
yarn manage init --local --instance apple-dev
yarn dev --instance apple-dev
```

Complete site setup and enable API access and built-in login. In Simulator,
the **Use local beta instance** button fills in `http://localhost:4323`.
If the server prints another port, enter that address manually. The opt-in
integration checks below require port 4323. For a physical device, use a
reachable HTTPS address.

## Features

- **Feed** shows the newest locally cached items. Tap tags to filter by any
  selected tag.
- **Search** finds text in cached titles and plain-text descriptions. Type
  `#` to choose a tag. Search filters are independent of Feed filters.
- **Random** picks items from the local mirror without repeating one until
  you've seen every match. Each site has its own history and Random tag
  filter. Swipe up at the bottom of a card for the next item or down at the
  top for the previous one. You can also use the arrows.
- **Editor** supports titles, rich descriptions, an attachment URL, and tags.
  New items start as unpublished. Save, publish, unpublish, and delete require
  a network connection. Changes are never queued for later.
- **Share extension** accepts web and document links. Open the app and connect
  a site first. Choose **microfeed** in the share sheet and review the
  destination, URL, title, description, and tags. **Publish posts the full
  link on the selected site.** Check for private details, especially after
  `?` or `#`, and remove them before publishing. If Safari provides a
  document without its URL, paste the original web address. The extension
  remembers selected tags per site.
- **Settings** shows sync details and the app version. Use it to sync,
  reconnect, or remove a site. To revoke access on the server, open
  **Account settings → App access** on that site.

## Build variants and device signing

| Scheme | Configuration | Default app bundle ID |
| --- | --- | --- |
| Microfeed Dev | DevDebug | `org.microfeed.ios.dev.debug` |
| Microfeed Dev | DevRelease | `org.microfeed.ios.dev.release` |
| Microfeed | ProdDebug | `org.microfeed.ios.prod.debug` |
| Microfeed | ProdRelease | `org.microfeed.ios.prod.release` |

The four variants have separate preferences, SQLite data, review history,
and Keychain credentials. Development variants support localhost. Production
variants require HTTPS for instance addresses.

For physical devices, use your own Apple Developer team, bundle IDs, and
App Group. Create `Configuration/Local.xcconfig` with your team ID and
reverse-domain prefix in place of the examples below. Git ignores this
file. [Base.xcconfig](Configuration/Base.xcconfig) loads it for both the app
and its share extension.

```xcconfig
DEVELOPMENT_TEAM = YOURTEAMID
MICROFEED_APP_BUNDLE_IDENTIFIER = org.example.fork.ios.$(MICROFEED_SERVER_ENV).$(MICROFEED_CLIENT_BUILD)
```

In **Signing & Capabilities**, check the team and bundle IDs for both
targets. Register the derived App Group and enable it for both targets.
The example above gives these values for DevDebug.

| Setting | Example |
| --- | --- |
| Microfeed | `org.example.fork.ios.dev.debug` |
| MicrofeedShare | `org.example.fork.ios.dev.debug.share` |
| Shared App Group | `group.org.example.fork.ios.dev.debug` |

Keep the environment and build variables so each variant stays separate.
The server registers the OAuth callback separately. Changing the signing
IDs leaves that callback unchanged.

## Tests

From the **Apple client** repository root, run `swift test`. This checks
the core package without a live server. The local discovery test skips by
default. To run it against your local server, use
`MICROFEED_LOCAL_TEST=1 swift test`. That check requires no credentials.

The [pull request checks](.github/workflows/ci.yml) run the core tests,
compile the app, share extension and UI tests for Simulator, and build an
unsigned iOS release. To run the UI tests locally, choose a simulator from
`xcrun simctl list devices available`. Use a disposable simulator to keep
test state separate from your own local data. Replace the device name below
if needed.

```sh
xcodebuild -project Microfeed.xcodeproj -scheme 'Microfeed Dev' \
  -configuration DevDebug -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath DerivedData CODE_SIGN_IDENTITY=- build

xcodebuild -project Microfeed.xcodeproj -scheme 'Microfeed Dev' \
  -configuration DevDebug -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath DerivedData CODE_SIGN_IDENTITY=- \
  -parallel-testing-enabled NO test
```

### Debug diagnostics

- `--verify-keychain` checks insert, read, update, and removal with synthetic
  credentials.
- `--verify-local` runs once per launch after sign-in and sync on
  `http://localhost:4323`. **Use a disposable local instance.** It creates an
  unpublished draft, checks its server-assigned ID and synced contents,
  edits and deletes that draft, and exercises token refresh and sync. An
  interrupted check can leave a draft titled `microfeed iOS verification`
  followed by a UUID. Inspect it manually before removing it.

These Debug flags write a verification result and connection, cursor and
error flags to `Library/Application Support/microfeed-verification.json`
inside the app container. Review and redact reports and screenshots before
sharing them, especially reports from older builds.

## Data and privacy

`MicrofeedCore` handles transport, OAuth validation, SQLite, and sync. The
app stores tokens in Keychain. The share extension uses the app's Keychain
access group and reads destinations and tag information from an App Group.

The local SQLite mirror separates content by site. Each page and its cursor
commit together. When a server requests a reset, the app builds a replacement
before swapping it in. The mirror directory is excluded from device backups.
Media attachments stay online. If a save response is lost, sync before
retrying to check whether the server accepted the change. The editor and
share extension reuse an idempotency key when retrying an unchanged new
item in the same session.

The description reader blocks scripts and remote resources. Web links open
in an in-app Safari browser. Displaying an attachment icon may send the link's
hostname to Google's favicon service. The app can fetch site artwork from a
URL supplied by the instance. The share extension may visit a shared link to
fetch its title and description before you publish. See the
[app privacy policy](https://www.microfeed.org/app-privacy/).

## Contributing

Include the Xcode version, device or simulator, reproduction steps, and test
results when reporting a problem. Use sample data and omit private site
addresses, saved content, credentials, signing files, and unredacted logs.
For a source change, describe how you tested it and keep the diff focused.
Please [report security and privacy issues privately](SECURITY.md).

## License and branding

microfeed for Apple uses the [GNU Affero General Public License v3.0](LICENSE)
(AGPLv3), the same license as the
[microfeed server](https://github.com/microfeed/microfeed/blob/main/LICENSE).
It covers the source code and the [bundled app icon, logo, and mark](App/Assets.xcassets)
from [microfeed](https://www.microfeed.org/).

If you distribute a fork, please use a distinct name and artwork so people
can distinguish it from the official app.
