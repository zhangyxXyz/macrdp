# macrdp Camera — building & activating the CoreMediaIO system extension (Phase 3)

This is the operator runbook for camera-redirection **Phase 3**: presenting the
redirected webcam (decoded by Phases 1+2) as a selectable macOS camera
(default name **Remote Camera**) via a **CoreMediaIO Camera system extension**. It covers the one-time
Apple-portal setup, the build, and activation.

**Historical upstream verification (2026-07-20).** A hand-assembled
(no-Xcode) `.systemextension` activates on real hardware, and a client webcam
redirected over MS-RDPECAM presents as a live macOS camera in Photo Booth. Before
changing anything here, read **"The four silent failure modes"** at the bottom — each
one fails with no error and cost real debugging time.

For the signed fork release, install both apps from the same archive and skip to
[activation](#activate-and-verify-on-the-target-mac). In **Media**, **Save name**
updates the camera without a rebuild. Stop its video stream and close camera
apps before changing names. **Reset to default** restores **Remote Camera**.
For GitHub-hosted releases, see [release signing](release-signing.md).

## Building the fork with your own team

The fork builds the camera extension from `gui/Sources/macrdpcamera` and embeds it in its own `macrdpController.app`. The installed Rust server already receives MS-RDPECAM and feeds the camera through CoreMediaIO. Signing the controller does not require rebuilding the server or changing its existing LaunchAgent, Screen Recording, or Accessibility grants.

The example uses `io.github.zhangyxxyz` as the controller prefix. Choose another available prefix if needed. The two IDs serve different purposes:

| Setting | Value for this fork installation |
|---|---|
| `BUNDLE_PREFIX` | `com.clintcan`, matching the existing server's launchd label `com.clintcan.macrdp` |
| `CONTROLLER_BUNDLE_PREFIX` | `io.github.zhangyxxyz`, making the controller ID `io.github.zhangyxxyz.macrdp.controller` |
| Embedded extension ID | Controller ID plus `.camera`; its bundle filename must be this ID plus `.systemextension` |
| Extension App Group and CMIO Mach service | Both use `<TeamID>.io.github.zhangyxxyz.macrdp` by default |

### Before enrollment: local packaging regression

Run from the checkout on macOS with Swift, the macOS SDK and Python 3. If the installed Command Line Tools' macOS 27 SDK cannot load `SwiftUIMacros`, set `SWIFT_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` in the environment for this build. Both Swift products use that SDK. The ARM64 build can be inspected on an Intel runner as well.

```sh
CAMERA_EXTENSION=1 CODESIGN_IDENTITY=- MACRDP_TARGET=aarch64-apple-darwin \
CONTROLLER_BUNDLE_PREFIX=io.github.zhangyxxyz \
CONTROLLER_STAGE_DIR="$PWD/target/camera-rehearsal/work" \
APP_DIR="$PWD/target/camera-rehearsal/out" gui/make-tray-app.sh
python3 scripts/check-camera-bundle.py target/camera-rehearsal/out/macrdpController.app --mode adhoc
```

This output is for static inspection only. The ad-hoc signatures carry the extension entitlements for inspection and cannot authorize activation on a default macOS installation. Leave the rehearsal bundle in `target/`.

### After enrollment: sign and notarize

1. Create a **Developer ID Application** certificate in your team and install it on the build Mac with its private key. `security find-identity -v -p codesigning` should show the identity. Register your **controller** App ID, enable **System Extension**, and generate a **Developer ID** provisioning profile for that App ID and certificate. [Apple's certificate guide](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
2. The extension is sandboxed and uses a macOS **TeamID-prefixed** App Group. Apple authorizes this form against the signing Team ID without separate group registration or a profile solely for this group. The script also accepts an extension-specific `CAMERA_PROVISION_PROFILE` if your team provisions it. The controller's system extension installation capability still requires its own profile. [Apple's macOS App Group rules](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)
3. Create the notary Keychain profile locally with `xcrun notarytool store-credentials macrdp-fork-notary` and follow the prompts. Copy `packaging/camera-signing.env.example` to `target/camera-signing.env`, set the certificate name and controller profile path, and select the SDK if needed. Credentials stay in Keychain. Source this file only for the controller build: the server packaging script uses `PROVISION_PROFILE` for its separate USB entitlement.

```sh
( . ./target/camera-signing.env && gui/make-tray-app.sh )
python3 scripts/check-camera-bundle.py target/camera-signed/out/macrdpController.app --mode distribution
```

The signed build checks the embedded extension, entitlements, signing team and profile before it submits to Apple. After notarization it validates the stapled ticket and Gatekeeper assessment. The example stages the resulting controller in `target/camera-signed/out/` for review.

## Activate and verify on the target Mac

For scripted activation, run the installed controller directly with
`/Applications/macrdpController.app/Contents/MacOS/macrdptray --activate-camera`.
This uses the same system extension request as the button in Settings. Leave
the process running during system approval. Exit status 0 means activated,
1 means the request failed and 2 means macOS requires a reboot.
The RDP redirection switch is a separate setting.

1. Quit the menu-bar controller, replace `/Applications/macrdpController.app` with the verified signed controller, and open it from `/Applications`. In **Settings → Media → Camera**, click **Enable macrdp Camera…** and approve your team's extension when macOS asks. In **System Settings → General → Login Items & Extensions**, look under **Camera Extensions** when grouped by category, or open the details for **macrdpController** when grouped by app. On macOS 27 the latter labels it a media extension. Leave the host app installed. `systemextensionsctl list` should show your team and your `.controller.camera` ID as **activated enabled**.
2. In FaceTime's **Video** menu or Zoom's video settings, select **Remote Camera** (or your custom camera name). When it is the only camera, FaceTime may show only **Automatic Camera Selection** and use it immediately. Check the camera name in Photo Booth's **Camera** menu. Before a client sends video, the extension displays a moving white stripe. This tests camera registration independently of Windows.
3. Enable **Camera redirection** in the fork's settings and **Apply & restart** at a time when a server restart can disconnect the client. In Windows `mstsc`, open **Show Options → Local Resources → More → Video capture devices** and select the webcam before connecting. Reconnect and confirm the selected Mac camera changes from the test pattern to live Windows video. Disconnect and repeat once to verify the next session. Record device visibility and actual moving video separately.

The historical live tests at the top of this guide used the project's previous signing identity. A new team build needs the activation and live-client checks above on its target Mac.

**Producer authentication is NOT enforced** — the extension accepts any client that
starts the sink. This is a deliberate, documented limitation: CMIO exposes no
trustworthy client identity (`signingID` is literally `"unknown"`, and `SecCode` can't
evaluate an external process from the extension's sandbox), so Apple's own sample and
SinkCam leave the hook an unconditional `return true` too. See failure mode #2 below —
an auth check here silently breaks the feed.

**Watching the extension requires `sudo`** (it runs as the `_cmiodalassistants` role
account; without `sudo` you see nothing at all, which looks like "it isn't logging"):

```
sudo log show --last 5m --info --debug --predicate 'subsystem == "com.clintcan.macrdp.camera"' --style compact
```

The quickest health check is actually on the macrdp side — it logs the sink feed at 90
frames and then once a minute (every ~90 frames with `RUST_LOG=macrdp::camera=debug`):
`dropped_full=0` with `enqueued` climbing means the extension is draining (working);
`enqueued` frozen at the queue capacity means it is **not**.

## Dev iteration & teardown

- **Replacing a running extension usually needs a reboot** (a running, in-use camera
  extension can't be hot-swapped in one session — Apple's own guidance). Dev mode
  removes the *version-bump* requirement but not necessarily the reboot. Budget for a
  reboot per meaningful reinstall.
- **Uninstall:** deactivate from the app (a `deactivationRequest` — wire a menu item if
  needed) or delete `macrdpController.app` (the extension auto-uninstalls when its host
  app is removed). `systemextensionsctl reset` nukes ALL extensions and typically needs
  SIP disabled — last resort only.
- **Logs:** `log stream --predicate 'subsystem == "com.clintcan.macrdp.camera"'` for the
  extension; `log show --predicate 'process == "sysextd"'` for activation failures.

## The four silent failure modes (all LIVE-DEBUGGED 2026-07-20 — read before touching this)

Every one of these fails **silently** — no error, no log, and `codesign`/`CMIODeviceStartStream`
both report success. Together they cost most of a day; none is guessable from the docs.

1. **The `.systemextension` bundle filename must equal its `CFBundleIdentifier`.**
   Otherwise `OSSystemExtensionRequest` fails with *"unable to find any matched
   extension"* — the request never even reaches `sysextd`. (Also needs
   `CFBundleSupportedPlatforms`; see the next section.)
2. **`CMIOExtensionClient.signingID` is the literal string `"unknown"`** for every
   client — it is NOT the code-signing identifier. Any auth check comparing it
   rejects the *legitimate* producer. Worse, a rejecting `authorizedToStartStream`
   surfaces to the producer as a bogus **`CMIODeviceStartStream` OSStatus `-4`**,
   which reads like a wrong-stream error and sends you down the wrong path. (A
   Team-ID-pinned `SecCode` check is also useless here — it can't evaluate an
   external process from inside the extension sandbox.) There is currently **no
   trustworthy way to authenticate the sink producer**; Apple's sample and SinkCam
   both leave the hook an unconditional `return true`, and so do we.
3. **`kCMIOStreamPropertyDirection` is INVERTED from its documented meaning.**
   Measured against our own extension (which registers source-then-sink), the
   **SOURCE reports `direction=1`** and the **SINK reports `direction=0`** — the
   opposite of the header's "0 = output / 1 = input". Picking the sink by direction
   makes the producer start the *source*, and **`CMIODeviceStartStream` returns
   SUCCESS on the wrong stream** while the extension's sink handlers never fire — so
   nothing drains the queue and every frame is dropped as "queue full". Select the
   sink by **stream name** (`kCMIOObjectPropertyName` → `*Sink*`) instead.
4. **macOS will not replace a same-`CFBundleVersion` system extension.** Re-activation
   silently keeps the old one running. Worse, a half-swapped state **splits the source
   and sink across two extension processes** (the old one keeps serving Photo Booth
   while the producer feeds the new one) and nothing works until a reboot.
   `make-camera-extension.sh` therefore stamps a **monotonic build number**.

**Debugging aids that made this tractable:**
- A CMIO extension's `os_log` is **invisible to a normal user** — it runs as the
  `_cmiodalassistants` role account. You must use
  `sudo log show --info --debug --predicate 'subsystem == "com.clintcan.macrdp.camera"'`.
  Without `sudo` you get *nothing*, which looks like "the extension isn't logging".
- Since the extension is otherwise opaque, macrdp logs **`enqueued`/`dropped_full`**
  at 90 frames, then once a minute (every ~90 frames at debug). `dropped_full` climbing with `enqueued` frozen at the queue
  capacity = **the extension is not draining the sink**; `dropped_full=0` with
  `enqueued` climbing = working.
- **Every extension code change costs a reboot to test cleanly.** Batch them.
- Diff against a known-good CMIO extension already on the machine (OBS Virtual
  Camera) — a `plutil -p` Info.plist diff found gotcha #1.

## Hand-assembly gotchas (RETIRED risk — LIVE-VERIFIED 2026-07-20)

A hand-assembled (no-`xcodebuild`) CMIO camera extension **does activate** — verified
end-to-end on real hardware: signed → notarized → `OSSystemExtensionRequest` →
approved → the test pattern rendered in Photo Booth, activating right alongside OBS's
extension. The Xcode fallback was **not** needed. But two things Xcode injects
silently are load-bearing and cost real debugging (both invisible to
`codesign --verify`, which passes without them):

1. **The bundle FILENAME must equal the `CFBundleIdentifier`** —
   `com.clintcan.macrdp.controller.camera.systemextension`, not an arbitrary name.
   `OSSystemExtensionRequest`'s bundle scan relies on it: a mismatched name fails with
   **"unable to find any matched extension"** (`extensionNotFound`) — the request never
   even reaches `sysextd`. (`make-camera-extension.sh` now names it `<id>.systemextension`.)
2. **`CFBundleSupportedPlatforms = ["MacOSX"]` is required** in the extension
   `Info.plist` — without it the OS doesn't treat the bundle as an installable macOS
   system extension. (Now in `camera-Info.plist`.)

Diagnosis method that worked: compare the failing bundle against a **known-good CMIO
extension already on the machine** (OBS Virtual Camera —
`/Applications/OBS.app/Contents/Library/SystemExtensions/*.systemextension`) — a
`plutil -p` Info.plist diff + a bundle-tree diff surfaced both gaps. The error
progression was the map: `extensionNotFound` (filename) → `code signature invalid`
(not notarized — sysextd validates far stricter than `codesign`; a Developer-ID sysext
MUST be notarized to activate with SIP on) → `needs user approval` (success).
