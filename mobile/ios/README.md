# Noble Chat for iPhone and iPad

The iOS app connects to Mumble servers. Its Swift package builds independently of the desktop client. Start with Xcode 26.6, XcodeGen and a device running iOS 17 or later.

## Build on macOS

Run these commands from this directory.

```sh
git -C ../.. submodule update --init -- 3rdparty/liboqs 3rdparty/argon2
brew install xcodegen cmake ninja
Scripts/prepare-file-crypto.sh
swift test --force-resolved-versions --no-parallel
Scripts/generate-project.sh
open App/NobleChat.xcodeproj
```

Select the NobleChat scheme, choose a development team and use a bundle identifier you control. Choose your iPhone or iPad as the destination and run the app. For a compile check without a signing identity, use the following command.

```sh
xcodebuild -project App/NobleChat.xcodeproj -scheme NobleChat \
  -destination 'generic/platform=iOS' -configuration Debug \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
```

Change [project.yml](App/project.yml) and regenerate the project after adding source files. The generation script copies the SwiftPM lockfile into the generated workspace and assembles the notices shown in Settings. The default build includes in-app push to talk. To enable the optional system control, provision the Push to Talk capability and run `MUMBLE_PUSH_TO_TALK=YES Scripts/generate-project.sh`. See [pushtotalk.yml](App/pushtotalk.yml).

## Verification

Build the pinned file libraries first with `Scripts/prepare-file-crypto.sh` (CMake 3.28+, Ninja and the two submodules above). Linux also needs the OpenSSL development package. On macOS the script packages host and arm64 iPhoneOS libraries as a local XCFramework. XcodeGen runs it automatically. To include the SDK for SwiftUI Previews, run `NOBLE_BUILD_PREVIEWS=1 Scripts/generate-project.sh`. The default build targets physical iPhones and iPads. Native artifacts are kept outside SwiftPM’s build directory.

On Ubuntu with Swift 6.4, `swift test --force-resolved-versions --no-parallel` also runs loopback integration tests when the Ubuntu `mumble-server` package and OpenSSL are installed. Each test uses a temporary database. The macOS tests exercise the portable package. Neither test suite exercises the microphone or Bluetooth routing on a phone.

### Checks on a physical iPhone or iPad

Select your signing team, an unlocked device and the **NobleChat** scheme. Use **Product → Test** to run NobleChatDeviceTests inside a development build. The suite uses synthetic messages, media, audio packets and files. It checks device-only Keychain storage under an isolated random service, iOS file protection after export, and binary safety-number QR decoding with Vision. It also runs the shared tests for drafts, invites, push to talk, media handling, VideoToolbox and file transfers. No microphone, camera, photo access or live server is required. The password tests share the app’s serial file worker to keep one memory-intensive password operation active at a time. The unsigned CI build compiles this bundle.

Before a device build is distributed, check the icon and name, connect to a private test server, verify push to talk and mute with a second client, and test audio recovery across a lock, interruption and headset change. Review signing, privacy disclosures, third-party notices and export compliance separately for distribution.

## Source and licenses

The Swift client is based on [Stephan Eichmeier’s Swift rebuild at 529fd55](https://github.com/stephensworld/mumble-iphoneos/tree/529fd5524ea31e76f2cd4f426c9ce889972dc6e1). The initial import preserves its app, package, tests, generated bindings and bundled libopus. The desktop CMake targets do not build this package.

See the [client and Mumble licenses](LICENSE), [libopus notice](Sources/COpus/opus/COPYING), [Swift dependency notices](SwiftNotices.txt) and [BoringSSL license](BoringSSL.LICENSE). The app icon is rendered from [NobleMark.svg](App/Mumble/Assets.xcassets/NobleMark.imageset/NobleMark.svg) at 1024 × 1024 in opaque RGB.

## Conversations and voice

Open Messages to see your current channel, recent threads and other people on the server. Use a channel's context menu for other channels. Private text and channel messages have separate drafts and unread counts. The voice bar always names the live voice channel, including while writing to one person.

A departed recipient or retired connection leaves a read-only thread. Copy or discard its unsent draft, then explicitly open a new thread to send again. History and drafts stay in memory during reconnects and are cleared when leaving the server. A successful text send means the client wrote the message to its transport. Mumble has no text delivery receipt.

**Echo & Noise Reduction** in Settings uses Apple’s voice processing and is on by default. While connected with the microphone available, **Microphone Mode** opens the iOS picker for Voice Isolation. Use it for fans and similar steady noise, which the Standard mode can amplify; people talking nearby can still get through. iOS remembers the choice for the app and does not let the app make it.

## Channel invites

Open a `mumble://` or `noblechat://` link and check the host, port and full channel path before joining. A link without a channel offers the root channel. You can reuse an existing connection, save a new server and its channel, or explicitly update a saved destination without replacing its credentials. A password from the link is used for this session only. The Share action creates a Mumble link without a username, password, certificate or access tokens.

The app waits for server sync and resolves each path segment beneath its parent. An unavailable, ambiguous or denied channel leaves the microphone disconnected. Retry or disconnect from the join panel. After a network interruption the app resolves the destination again and waits for confirmation before resuming capture.

## Chat attachments

Use the plus button to select a photo, GIF or WebM from Photos or Files. Check the conversation in the preview and tap Send attachment. Still photos are downsampled and re-encoded as JPEG without copying EXIF or GPS. GIF and WebM files keep their original bytes and metadata. Chat attachments have the same visibility as chat text, including to the server.

The app honors the server's HTML, text and image limits and caps inline markup at 2 MiB even on unlimited servers. It shows up to four embedded attachments per message. It never fetches remote images. ImageIO bounds dimensions, pixel count, frame count and decoded memory. GIFs animate in the expanded viewer. WebM playback starts muted after a tap and pauses when the app goes into the background. It uses the device's codecs in an isolated, script-free WebKit view. Share the clip to a compatible player if necessary.

The tests in [ChatMediaTests.swift](Tests/MumbleModelTests/ChatMediaTests.swift) use small synthetic images and a VP9 WebM encoded as HTML with the desktop client's Qt `embedDataUrl` function. On macOS the suite also decodes the images and verifies that re-encoding strips source metadata.

## Watching a share

Tap **Watch** beside a live screen or camera in your channel. Pinch and pan to inspect details, or double-tap to zoom in and reset. The voice controls continue to target the current channel. Closing the viewer, leaving the channel, a share ending, disconnecting or putting the app in the background ends the subscription. A static desktop stays visible. If the decoder cannot display an initial or recovery frame within 12 seconds, tap **Try again** to make a new request.

[Version 2 of the video relay](../../docs/dev/VideoRelay.md) lets the app decline video at login and request just the selected sender. Version 1 still forwards all eligible shares. On those servers the app discards unselected packets locally, so watching less may not reduce data use. The viewer accepts bounded H.264 Annex B frames from the desktop client over encrypted UDP or the TCP tunnel. It waits for an IDR frame after loss. The app does not capture or broadcast a camera or screen.

The [protocol sources](Proto/README.md) are shared with the server. On Linux, run the loopback tests with a built fork server to enable both video transport cases.

    MUMBLE_FORK_SERVER=/absolute/path/to/mumble-server swift test --force-resolved-versions --no-parallel

## Sending and saving encrypted files

1. Join a channel on a server with the file relay. Tap the locked document in the server, chat or video view, then **Enable for this connection**. Both people need file transfers on. Reconnecting starts with transfers off.
2. Choose a person and then **Choose file**. A private conversation offers only that person. The original bytes and metadata go to the selected recipient. To add a password, share it with the recipient another way.
3. Check the name and tap **Send**. With a new contact, compare all twelve groups of the safety number in person or over another trusted connection within one minute. Confirm a match on each device that asks for verification. You can also display the desktop-compatible QR code. Cancel if anything differs.
4. Tap the locked document again to see requests and progress. The badge counts transfers that need attention. Enter the password when prompted. **Delivered** means that the other device verified the file. A verified download stays private until you choose a folder and save it.
5. Save downloads before leaving the channel, disconnecting or turning the feature off. An existing file blocks a save. Choose another name or folder to retry. Never open an unexpected attachment.

When sending to a desktop for the first time, open the transfer on your phone. If the desktop asks for verification first, the recipient can choose **Let sender compare**. Compare the numbers, confirm on the desktop, then confirm on the phone when prompted. Otherwise the recipient can right-click your name and choose **Show file safety number** or **Verify file identity**. If an older desktop cannot show a number yet, have the desktop user send the first file instead.

An identity change blocks the transfer. Contact the person independently to confirm the change. Only then use **Review saved verification** and **Reset verification**, and compare numbers on the next transfer. A reset cancels this contact’s open transfers, including unsaved downloads.

## Encrypted file protocol

The MumbleFiles package implements the [desktop protocol](../../PROTOCOL.md) with the fork's pinned liboqs and Argon2 libraries. Apple builds use CryptoKit. Linux builds use Swift Crypto. The file includes a signed manifest and a separate key envelope for each recipient. Both identities must match the authenticated session. Password mode requires the session and a password of at least eight UTF-8 bytes. The app limits each file to 256 MiB or the server limit, whichever is smaller. It accepts Argon2 memory costs from 64 through 256 MiB and sends with the desktop default of 256 MiB.

To run the cross-client tests on Linux or macOS, configure the [desktop build](../../docs/dev/build-instructions/README.md) in the repository's `build` directory with client and tests enabled. From this directory run the following commands.

```sh
cmake --build ../../build --target NobleFilePeer
MUMBLE_FILE_PEER="$(realpath ../../build/tests/NobleFilePeer)" \
    swift test --force-resolved-versions --no-parallel --filter MumbleFilesTests
```

The test peer uses anonymous pipes in place of the relay. It compares both representations of the safety number and runs the Qt file engine in both directions, with and without a password. A passing run requires identical file bytes and an authenticated delivery receipt. These tests skip the desktop peer when the environment variable is absent.

### Storage and trust

Noble Chat keeps a separate file identity and contact pins in the device-only Keychain while the phone is unlocked. A contact is identified by the server certificate and the exact username. Pin creation requires explicit verification of the authenticated identity. A changed key blocks the transfer. A reset removes only the pin shown to the user. If a pin is removed and re-created, approvals for the older pin expire.

Sending reads one regular file twice. The second pass checks its contents against the first and stages encrypted chunks for retries. A receiver checks the signed sizes before accepting chunks, including while it is waiting for a password. Both directions use private, unlinked temporary files. Closing the app discards transfers that have not been saved.

A delivery receipt means the app verified the complete file, including the signed Merkle root. Saving or discarding a verified copy preserves a pending receipt. Resetting the contact blocks it. A receipt says nothing about whether the recipient saved or opened the file. Saving rechecks all chunks, syncs the complete output in an Apple replacement directory and publishes it with an exclusive rename in the chosen folder. Desktop dotfiles and names containing colons keep their authenticated names on the wire. Files gets a visible suggested name, which you can edit to avoid collisions. If the provider cannot publish safely, choose another folder. The encrypted copy remains available to retry while the transfer is open.

### Transfer lifecycle

Each transfer belongs to one connection, one private recipient and one continuous stay in a channel. A rename, channel change, departure, loss of support or disconnect invalidates the request. The app allows one outbound transfer, up to four open transfers in total and 256 MiB of incoming files across them. The effective outgoing limit accounts for the relay's per-chunk tags. Small server budgets reduce chunk size and pace uploads at 90 percent of the tighter upload or aggregate budget.

A new contact gets 60 seconds to compare the safety numbers. If the reply to the signed M2 is still awaiting confirmation after a short delay, the sender displays a read-only comparison. This keeps the original handshake deadline and cannot grant approval. The phone asks for verification only after the handshake finishes. A sender releases its manifest only after verification. Incoming chunks may be staged encrypted while approval is pending. The app withholds metadata, decryption and receipts until both approval and a signed manifest are present. If the file requires a password, the sender can wait up to five minutes for a receipt.

One chunk at a time waits for relay admission. Retries reuse its exact ciphertext. The sender can receive the authenticated delivery receipt before or after the final admission. Both must arrive before it shows Delivered. A cancellation or stalled transfer releases its private staging files.

### Testing the file relay

The [relay integration test](Tests/IntegrationTests/FileRelayTests.swift) connects three clients, verifies the two participants, sends and saves a file, and checks that disabling transfers removes eligibility. On Linux, set `MUMBLE_FORK_SERVER` as above. It also inspects the third client's wire messages for unintended delivery.

On macOS, start an isolated fork server on the loopback interface with file transfers enabled. Run `NOBLE_TEST_PORT=64738 swift test --force-resolved-versions --filter FileRelayTests` with its port. This test accepts the local test server's temporary TLS certificate and uses disposable in-memory identities. Production transfers require a TLS certificate and the device Keychain. Neither capability is advertised until explicitly enabled on a supported connection. Outgoing transfers become available only after the opt-in write succeeds. A cancelled opt-in or a relay downgrade closes the local service and withdraws both capabilities while connected. Restoring relay support requires a fresh opt-in.
