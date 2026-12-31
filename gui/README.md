# macrdp Controller (menu-bar app)

A small AppKit menu-bar (tray) app that **controls** the macrdp LaunchAgent and
its `config.env` — start/stop the server, flip feature toggles, jump to the
permission panes, and open the log. It's a separate controller process, not the
server: quitting it leaves macrdp running under launchd.

## Why a separate process (not UI inside the Rust binary)

macrdp's tokio runtime owns the main thread, but AppKit's menu bar **must** run
on the main thread — so an in-process UI would mean restructuring the carefully
tuned threading/QoS model. The controller sidesteps that entirely: it drives
the server through `launchctl` and the shared `config.env`. TCC is unaffected —
the Screen Recording / Accessibility grants belong to the macrdp *binary* (the
API caller), and this controller needs none of them.

## Interface language

The status menu and settings sidebar share a language picker. The controller
stores `interfaceLanguage` in its own preferences. Open windows and menus update
without writing `config.env` or restarting the server. The server reads the
preference when it sends a notification about failed automatic unlock attempts.

See [Contributing translations](../docs/translations.md) for the resource layout,
English fallback and checks. Keep diagnostic logs and command-line output in
English so the controller can continue to recognize server messages.

## Build & install

Prereq: build the server bundle (`../packaging/make-app.sh`). You do **not**
need to run `install-launchagent.sh` — the controller **self-installs** the
LaunchAgent and onboards the Keychain password on first **Start** (see below).

```bash
./make-tray-app.sh                                  # -> /Applications/macrdpController.app
APP_DIR="$HOME/Applications" ./make-tray-app.sh     # or install without sudo
open "/Applications/macrdpController.app"            # display icon appears in the menu bar
```

Built with plain SwiftPM (no `.xcodeproj`): `swift build -c release` produces
the executable, `make-tray-app.sh` wraps it into a signed `LSUIElement` bundle
in `target/` and installs it.

Use the server's `BUNDLE_PREFIX` (default `com.clintcan`) when packaging the
controller. The controller's Info.plist records `$BUNDLE_PREFIX.macrdp` as the
LaunchAgent it manages. Its own bundle ID defaults to `$BUNDLE_PREFIX.macrdp.controller`.
Set `CONTROLLER_BUNDLE_PREFIX` to sign the controller and its embedded camera under
your own identifiers while keeping the same server. See the [camera build guide](../docs/camera-extension-setup.md).

## First-run self-install

Copy both apps to `/Applications` and open **macrdpController**. The
[setup guide](../docs/user-manual.md#first-start) opens on first use and when access is missing unless reminders are disabled.
**Start Server** looks for `macrdp.app` alongside the controller, then in
`/Applications` and `~/Applications`. It asks for your Mac account password if
needed, stores it in Keychain using `security` and installs the LaunchAgent.
The first start leaves the agent launched by `bootstrap` running so it can
finish presenting its permission prompt.

No Terminal, no `install-launchagent.sh`. For unattended/MDM deploys there's a
headless equivalent:

```bash
macrdpController.app/Contents/MacOS/macrdptray --install-agent   # locate + write + load agent
macrdpController.app/Contents/MacOS/macrdptray --print-paths      # diagnose resolved paths (no side effects)
/Applications/macrdpController.app/Contents/MacOS/macrdptray --activate-camera
```
(`--install-agent` assumes the Keychain password is set separately.)

`--activate-camera` requests activation of the installed controller's embedded
camera extension. Keep it running until macOS approval completes. It exits with
0 on activation, 1 on error and 2 if macOS requires a reboot. This leaves the
server and its redirection settings untouched.

## Checking permissions

The server publishes `permission-status.json` in `~/Library/Application Support/macrdp/`.
The controller checks the running agent's PID and start time before using that report
or writing `permission-request.json`. Requests target only the current process.

**Recheck** asks the server to run its own executable in `--permission-probe` mode.
This short-lived process checks both permissions and exits before initializing
credentials, capture or the listener. If it sees a grant the running process cannot
use yet, the controller marks that permission **Allowed, restart required**. The
controller can then send a separate `apply` request after both grants are confirmed.
The running agent rechecks grants and defers until connections, display restoration
and delayed locking are finished. A stopped agent stays stopped. Manual **Restart
Server…** disconnects active clients. A text-only denial can instead be retried
once on the next connection after both live and fresh recording checks pass.

Automatic restart requires PID 1 as the parent and an `XPC_SERVICE_NAME` matching
the server's bundle identifier, including any custom `BUNDLE_PREFIX`. A process
orphaned by a terminal can also have PID 1 as its parent. Without a matching
label, restart the server manually after granting access.

At startup the server requests at most one missing permission, starting with Screen
Recording. It waits 24 hours before asking automatically for the same missing grant
again. **Ask Again** opens the matching settings pane even if macOS suppresses the
dialog. The server waits five seconds between manual requests for the same grant.
**Open Settings** opens that pane without requesting access.

## Settings and display behavior

### Camera and microphone names

In **Settings → Media**, edit **Camera name** or **Microphone name** and
click **Save name**. **Reset to default** restores **Remote Camera** or **Remote Microphone**. The
refresh button reloads that device's actual name and discards edits in that
field. These controls work even without an RDP session and leave unrelated
settings drafts and the running RDP server alone.

**Show microphone only during a session** hides the microphone until a
client redirects it. It stays listed while a local app records from it. The
latest driver lets you edit its name even when the device is hidden. Use
**Update macrdp Microphone…** if the visibility control is disabled.

Install the updated camera extension and microphone driver once. A controller
built with `CAMERA_EXTENSION=1` carries both, so updating an older installation
does not require replacing the RDP server. The driver installer restarts Core
Audio during installation. Later renames require no rebuild, signing or admin
prompt. Close apps using the camera and stop any incoming webcam stream before
renaming it. Reopen apps that cache a device list. An older server that has
already redirected video may need a restart after renaming the camera. Update
the server as well to refresh the video queue automatically.

Names apply to all users of this Mac. Use a single line of up to 64 UTF-16
units without control characters. The camera extension stores its display name
in its own preferences and publishes a replacement device with the same UID.
The microphone driver saves its name in Core Audio host storage and notifies
listeners. These are local device properties. Other local processes with write
access to those properties can also rename the devices. The names do not
change signing identities, the RDP protocol, or which devices the server feeds.

### Server settings

Choose **Show macrdp…** in the menu bar. The sidebar groups settings into
**Status**, **Connection**, **Display**, **Media** and **Advanced**. Use ⌘1
through ⌘5 to switch sections. **Connection** controls network access and
connection quality reporting. **Media** contains H.264, audio and device
redirection. New configurations enable H.264 and network quality reporting by
default. Existing explicit settings remain in effect.

In **Media**, **Remote-only playback** follows the Mac's default output unless
you choose a different scope under **Capture and mute**. Other outputs may
still play locally. **Specific output device** remembers the selected device
by UID and waits for it to reconnect if it goes offline. Both modes require one
mono or stereo Float32 output stream. Forwarding and muting pause while the
target is unavailable or unsupported. **All output devices**
also mutes virtual devices, which can interrupt audio routed between apps.

Open **Display** for the options below. Changes stay in a draft until **Save** (server
stopped) or **Apply & restart**. Applying while running disconnects remote
sessions. You can keep editing during a save or restart. When the operation
finishes, those edits remain in the draft. **Reload** discards the draft and reads external edits.
Double-clicking the running controller app also opens Settings, or brings its
existing window forward without interrupting an Apply operation.

- **Resolution policy:** follow the RDP client's requested size, or keep a fixed
  Mac display pixel size. This follows the RDP request, which is not necessarily
  the remote monitor's native resolution.
- **Initial / fallback pixel size:** common presets include 3840 × 2160 (4K).
  Existing custom sizes are retained; width and height can also be entered.
- **Allow resolution changes during a session:** controls dynamic resolution
  requests when following the client. A compatible client must send those
  requests. It does not disable independent automatic scale selection.
- **Mac interface scaling:** 100%, 200% HiDPI, or follow client scale
  (experimental). 3840 × 2160 with 200% requests a 1920 × 1080 point workspace
  rendered at 4K. Auto selects supported Mac scaling; arbitrary Windows scale
  factors are not promised.
- **Primary screen** supports keeping the physical panel on, detaching it or
  blanking it. **Media** shows physical-display HiDPI capture when the virtual
  display is off.
- **Move windows to the remote session while connected** moves windows to the
  virtual display and restores them on disconnect. With the local screen on,
  **Make the remote display the main one while connected** also moves the Dock,
  menu bar and new windows to the remote display.
- **Use all of the client's monitors** is experimental. Enable the virtual
  display, follow the client's resolution and choose **Keep local screen on**.
  Enable multiple monitors in the RDP client too. Multi-monitor sessions run
  at 1× scale.

The controller probes `--capabilities` on the LaunchAgent's server executable.
New display controls require advertised key support, and saving requires
`--check-config`. A matching version label alone is insufficient. Unsupported
servers show an explanation instead of silently accepting unsupported options.

**Status** reports client-requested pixels and scale, RDP output pixels, Mac
workspace points, backing pixels, remote interface scale, Mac rendering scale and
native pixel capture separately. Unknown or missing
fields stay **Unknown**. Display phase is independent of server startup and
H.264. Fallback details are shown only when the server reports a degraded display.
The current session state comes from the server; TCP observations are labeled
separately and do not prove a negotiated client capability. Historical log
fingerprints are not presented as current client identity. **Advanced → Permissions**
shows the current server’s startup checks. Restart the server after changing
Screen Recording or Accessibility, then click **Refresh Status**.

Enable **Advanced → Live statistics endpoint** to obtain schema 2 display and
startup status through the per-user Unix socket at
`~/Library/Application Support/macrdp/stats.sock`. The controller never connects
to the legacy TCP statistics port. Upgrade the server together with the controller
if you use this opt-in feature. Apply checks that the new server process is
listening on the configured TCP port. With statistics enabled, it also checks
the configuration revision and startup phase. Older servers without the
optional `startup.listening` field and servers with statistics off use a local
`lsof` check scoped to the new PID and port. Permission warnings are shown
separately. Remote display status requires an actual connection.

Restart commands have a separate 75-second limit so native shutdown cleanup can
finish before the 12-second startup check begins. Process and port checks use
a 2-second timeout. Other configuration commands default to 8 seconds. The LaunchAgent uses `ExitTimeOut=60` and
`ProcessType=Interactive`. Opening the controller updates an existing plist
and preserves its environment variables. The new launchd settings take effect
when the agent is reloaded or at the next login.

## Reliable configuration saving

The controller reads the server's plain `KEY=value` grammar, including `export`
followed by whitespace and one matching pair of single or double quotes. It
never executes shell syntax. Last duplicate values are read consistently; when
a key is edited, its occurrences become one canonical assignment. Unrelated
keys, comments and `EXTRA_FLAGS` are preserved. Validation conflicts must be
resolved explicitly; validation warnings are presented for review before saving.

The controller rejects control characters and line breaks in changed settings.
App exclusions accept only bundle identifiers with ASCII letters, digits, dots
and hyphens. A private candidate is validated without side effects, then atomically replaces
the whole file once. External edits detected since loading or during validation
abort the save. Sensitive temporary and recovery files are created with owner-only
permissions from the first byte (preserving stricter existing owner permissions).
The previous bytes are kept in `config.env.previous`. A failed restart or startup
verification restores those exact bytes and attempts to restart the previous
configuration; the UI reports both failures if recovery cannot be verified.
An external edit after replacement is never overwritten by rollback.

## Build verification without installing

From the repository root:

```bash
swift build --package-path gui --scratch-path gui/.build --product macrdptray
swift run --package-path gui --scratch-path gui/.build ConfigSupportTests
```

The Foundation-only test executable covers parsing, duplicate keys, comment and
unknown-key preservation, rejected candidates, external edits, atomic save,
rollback, concurrent controllers, private file permissions, EXTRA_FLAGS grouping
and protocol version/unknown-value handling.
It does not launch the server or touch user configuration. This target works with
Command Line Tools installations that do not include XCTest.

On CLT installations whose macOS 27 SDK requires an unavailable SwiftUIMacros
plugin, an already installed macOS 26.5 SDK can be selected for this build only:

```bash
swift build --package-path gui --scratch-path gui/.build -c release \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk --product macrdptray
swift run --package-path gui --scratch-path gui/.build \
  --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ConfigSupportTests
```

When installing later, `gui/make-tray-app.sh` accepts the same SDK path through
`SWIFT_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`. The install
script builds only the controller product.

The build-only commands above do not change `xcode-select`, install Xcode, install the controller, or
restart a service. Full interactive testing still requires launching a staged
controller against a disposable test service; compilation alone does not verify
macOS virtual display or real Windows client negotiation.

## Distribution

Use ad-hoc signing for local development only. For distribution, sign with a
Developer ID Application certificate and notarize. The following example builds
the controller alone. Enter the requested credentials at the interactive
prompt so the password stays out of shell history.

```bash
xcrun notarytool store-credentials macrdp-notary

CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  NOTARIZE=1 NOTARY_PROFILE=macrdp-notary ./make-tray-app.sh
```

For camera support, also set `CAMERA_EXTENSION=1`, `CONTROLLER_BUNDLE_PREFIX`,
`TEAM_ID` and `PROVISION_PROFILE` as described in the
[camera build guide](../docs/camera-extension-setup.md). The server’s launch
label follows `BUNDLE_PREFIX` independently of the controller’s signing identity.
Keep the certificate’s private key and notarization credentials out of release
archives and source control.

## Notes
- To auto-launch the controller at login: System Settings → General →
  Login Items → add `macrdpController.app` (the server itself already
  autostarts via its own LaunchAgent).

## Remote modifier positions

**Advanced → Modifier key positions** separates modifier positions (`MODIFIER_LAYOUT`) from
Ctrl editing compatibility (`MAP_CTRL_TO_CMD`). Standard, left Win/Alt swap,
and both-side swap are available when the server advertises `modifier_layout`.
The left-only swap leaves right Alt unchanged; both-side swap may affect AltGr.
Option shortcut labels display the physical keys for the selected policy.
Physical maintenance chords remain Ctrl+Alt+G and Ctrl+Alt+Shift+R. Settings are
staged until Apply and restart, with server validation and activation checks.
