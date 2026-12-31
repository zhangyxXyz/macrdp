# macrdp user manual

macrdp lets you use your Mac from another computer with Microsoft's Remote Desktop: the
**Windows App** (Windows, macOS, iPhone, iPad, Android), Windows' **Remote Desktop Connection**
(`mstsc`), or **FreeRDP** on Linux. You see the Mac's desktop, type and click on it, hear its
sound, copy and paste between the two, and can bring your own drives, microphone, webcam and
smart card into the session.

This manual covers installing it, connecting, and every setting in the controller. For the
technical detail behind each feature, see the [other guides](../README.md#documentation).

- [What you need](#what-you-need)
- [Install](#install)
- [First start](#first-start)
- [Connect](#connect)
- [The controller](#the-controller)
- [Common setups](#common-setups)
- [Bringing your devices along](#bringing-your-devices-along)
- [Keyboard and shortcuts](#keyboard-and-shortcuts)
- [Troubleshooting](#troubleshooting)
- [Updating and removing macrdp](#updating-and-removing-macrdp)

## What you need

- A Mac with **Apple silicon** (M1 or later), on **macOS 14 Sonoma** or later.
- Your **Mac account's password**: clients log in with your Mac user name and password.
- A client on the other computer: the Windows App, Remote Desktop Connection (built into
  Windows), or FreeRDP.
- To connect from outside your home or office network, a **VPN** (ZeroTier, Tailscale, WireGuard
  or similar). Don't expose the RDP port directly to the internet.

## Install

Download the Apple Silicon ZIP and `SHA256SUMS` from
[this fork’s release page](https://github.com/zhangyxXyz/macrdp/releases).
To check the download, run `shasum -a 256 -c SHA256SUMS` from the directory
containing those two files. The ZIP name must match the checksum entry.

Unzip the archive and move **macrdp.app** and **macrdpController.app** together
to **Applications**. Both come from this fork and use Developer ID signing and
Apple notarization. The controller contains the camera extension and the
microphone driver installer. No additional RDP package is needed.

| App | What it is |
|---|---|
| **macrdp** | The server. It runs in the background; you never open it yourself. |
| **macrdpController** | A menu-bar app to start and stop the server and change its settings. |

## First start

Open **macrdpController** from Applications. The guide opens on first use and when
permissions go missing. With access ready, reopening the app opens Connection settings.
Select **Don’t show the setup guide automatically** to hide reminders without disabling
checks. **Setup Guide…** remains available from the menu bar.

![Setup guide with Screen Recording allowed and Accessibility still needed](images/manual/setup-permissions.png)

1. Click **Start Server**. The controller saves your Mac password in your login Keychain and
   sets the server to start whenever you log in.
2. Click **Open Settings** beside **Screen Recording** to share the desktop. Turn on **macrdp**.
   If it's missing, drag **macrdp.app** from the guide into the list or use **+** to add it.
   **Show in Finder** reveals the server app. The controller itself needs neither permission.
3. Repeat for **Accessibility** so you can use the remote keyboard and mouse.
4. Return to the guide or click **Recheck**. This checks both permissions without requesting
   access or interrupting a connection. **Ask Again** requests one missing permission and opens
   its settings pane even if macOS no longer shows a prompt.
5. **Allowed, restart required** means macOS has recorded the grant but the running server
   may still lack access. Keep the controller running. When both permissions are granted,
   it asks the server to restart if needed after connections and pending display work end.
   **Manual restarts disconnect active clients.**
6. To accept connections from other computers, click **Connection Settings…**, turn on
   **Allow connections from the network**, and click **Apply & restart**. With this option off, only
   this Mac can connect.

**Unchecked** means the controller has no report from the running server. **Unconfirmed**
can mean a check failed or the next connection needs to verify capture. Follow the hint
in the guide. A passive check never starts a capture.

During a one-time Screen Recording recovery attempt, audio capture stays off until
the server receives a fresh video frame. If you see the desktop but hear no sound,
reconnect once after the picture appears.

In mirror mode the server can listen without Screen Recording. If authentication succeeds
but the client reports insufficient privileges, check Screen Recording for **macrdp.app**.
The message in mstsc may look like an account login restriction.

> **After a reboot, someone has to log in before you can connect.** macrdp runs inside your user
> session, which only exists once you've logged in. To get in remotely after a reboot, log in
> once with macOS Screen Sharing, then connect with Remote Desktop.

## Connect

You need the Mac's address (in **System Settings › Network**, or your VPN's address for the Mac)
and the port, **3390**. Connect to **`<address>:3390`**, for example `192.168.0.20:3390`.

- **Windows App** (any platform): add a PC with the address `192.168.0.20:3390`, then connect.
  Log in with your **Mac user name** (the short one, as in your home folder) and password.
- **Remote Desktop Connection (mstsc)** on Windows: type `192.168.0.20:3390` as the computer and
  click **Connect**; it asks for the user name and password.
- **FreeRDP** on Linux or macOS:
  `sdl-freerdp /v:192.168.0.20:3390 /u:<mac-user> /gfx:AVC420 /sound`
  Without `/sound` FreeRDP plays no sound. Add `/drive:<name>,<folder>` to bring a folder and
  `/microphone` for the microphone (on macOS: `/microphone:sys:mac,channel:2`, see
  [Bringing your devices along](#bringing-your-devices-along)).

**The certificate prompt.** The first time, the client warns that it can't verify the remote
computer's identity: macrdp uses its own certificate, named after your Mac. Accept it (most
clients let you remember the choice). To be sure you're talking to your own Mac, compare the
fingerprint the client shows with the one in
`~/Library/Application Support/macrdp/cert.pem` (`openssl x509 -in cert.pem -noout -fingerprint -sha256`).

**One person at a time.** macOS has one desktop on screen at a time, so macrdp serves one
session. If you connect from a second computer, it takes over the session and the first one is
disconnected.

**Retina clients.** A Mac, iPad or other high-resolution client looks sharpest with its
"Optimize for Retina displays" (or similar) option on, and macrdp's **Mac interface scaling** set to 200%
([Display](#display)). Over a slow VPN, leaving that option off is lighter on the link.

## The controller

Click the menu-bar icon for the controller's menu:

| Item | What it does |
|---|---|
| *macrdp — running (pid …)* | The server's state; a warning appears below it if the server can't start. |
| **Show macrdp…** | Opens Connection settings or the guide if access is missing and reminders are enabled. |
| **Language** | Changes the controller language immediately, even during a remote session. |
| **Setup Guide…** | Reopens the [guide](#first-start) to manage permissions. |
| **Start** / **Stop** / **Restart** | Starts or stops the server. The first Start sets everything up. |
| **Re-enter Password…** | Shown if the stored password no longer works (for example after you changed it). With a password file (`PASSWORD_FILE`) the menu says so instead: fix the file and the server reads it again. |
| **Quit Controller** | Closes the controller; the server keeps running. |

Choose **Language** from the menu bar or use the globe in the settings sidebar.
**System Default** follows your Mac’s preferred languages and falls back to English.
You can also select **English**, **简体中文**, **繁體中文** or **日本語**.
The controller remembers your choice and updates open windows, including the
setup guide, without losing unsaved edits or changing your remote keyboard layout.
macOS controls the language of system dialogs.

The settings window has five sections. Edit a draft, then choose **Save** when
the server is stopped or **Apply & restart** when it is running. Restarting drops
connected clients. The controller checks the candidate configuration first and
asks you to review any warnings. **Reload** discards the draft. Device names
have separate **Save name** buttons.

You can keep editing while the controller saves and restarts. Any changes you
make after clicking **Apply & restart** stay in the draft for the next save.
The controller verifies that the new server is listening on its TCP port.
If startup verification fails, it tries to restore the previous configuration.
Check **Status** and the log before reconnecting. A running listener may still
need Screen Recording or Accessibility permission.

### Status

![The Status section](images/manual/settings-status.png)

Start, stop or restart the server and check its process ID. With **Live statistics
endpoint** enabled in [Advanced](#advanced), Status shows the current process’s
startup checks, negotiated display size and scale, audio capture state and H.264
telemetry. An observed TCP peer alone cannot establish a client’s identity or
whether authentication succeeded. Missing measurements appear as unknown.

### Connection

![The Connection section](images/manual/settings-connection.png)

- **Allow connections from the network**: on to accept other computers; off for this Mac only.
- **Report connection quality to the client**: lets Windows clients show the real connection
  quality. The server measures delay with small probes and estimates bandwidth from
  large updates during the session. Reporting is on by default.
- **Change Account Password…**: update the stored password after you change your Mac password.
  With `PASSWORD_FILE` in `config.env` the server reads the password from that file instead,
  and this section shows the file rather than the button.
- **Set Up Remote Desktop Preset**: one click for the typical unattended setup (a virtual display,
  the Mac's own screen switched off while connected, H.264 video, the app switcher). Review the
  result, then save the draft.

### Display

![The Display section](images/manual/settings-display.png)

- **Headless virtual display** creates a display for authenticated capture. It
  shares the logged-in Mac desktop. After the last session, the server waits
  briefly for a reconnect and restores the physical displays before cleanup.
- **Resolution policy** follows the client or keeps a fixed pixel size. Set an
  initial size and choose whether to allow resolution changes during a session.
  With a fixed policy the configured size stays in effect. **Mac interface
  scaling** offers 100%, 200% HiDPI or experimental client scaling. For example,
  3840 × 2160 at 200% provides a 1920 × 1080 point workspace.
- **Move windows to the remote session while connected**: when you connect, your open windows move
  to the remote display; when you leave, they come back to the Mac's screen.
- **Make the remote display the main one while connected**: the Dock and menu bar move to the
  remote display while you're connected, and come back when you leave.
- **Use all of the client's monitors (experimental)**: with "Use all my monitors" in mstsc, or
  multiple displays in the Windows App, each of your monitors gets its own remote display.
  Use client-controlled resolution and **Keep local screen on**. Multi-monitor
  sessions use 1× scaling.
- **Physical panel**: what happens to the Mac's own screen while you're connected:
  - *Keep local screen on*: it stays as it is (the default);
  - *Detach*: it switches off and your apps move to the remote display;
  - *Blank (lockable)*: it's covered with black, and the Mac can still be locked;
  - *Blank (can't lock)*: an older blanking method; while connected, the Mac **can't be locked**.

  *Blank (lockable)* hides the local screen quickly. *Detach* can take around
  10 seconds per transition on some Macs. Allow the displays to finish restoring
  before diagnosing a failed reconnect.

  These modes cover the screen only while someone is connected. When the last client leaves, the
  screen comes back, and it can show windows from the session: on a MacBook with no external
  monitor the remote display *is* the Mac's desktop, and elsewhere the windows come back if *Move
  windows to the remote session* is on. If nobody at the Mac should see them, turn on **Lock while
  away** below.
- **Lock while away (experimental)**: lock the Mac when the last client leaves, and optionally
  unlock it automatically when you reconnect. Needs one of the Detach or Blank modes, and
  "Require password" set to *Immediately* in macOS's Lock Screen settings.

**Display wake timeout** controls how long automatic unlock waits for a sleeping
display after authentication. The range is 1–15 seconds and the default is 3.
Automatic unlock can unlock a Mac locked for any reason. Anyone physically at
the Mac can use the desktop while it is unlocked.

### Media

![The Media section](images/manual/settings-media.png)

- **H.264 video** is enabled by default. Clients without H.264 use the legacy path.
- **Bitrate**: the most video data per second. With **Adaptive bitrate** on, macrdp lowers it
  when the network gets congested and raises it again when it clears; leave that on, especially
  over a VPN.
- **Sharp text**: when the screen is still, macrdp sends text and interface details again
  without compression, so they look crisp instead of slightly blurred. Leave it on; it works with
  H.264 and in one-monitor sessions. (Config key `LOSSLESS_TEXT`.)
- **HiDPI capture**: for the Mac's *physical* screen only (without the virtual display): sends its
  full Retina resolution.
- **Remote-only playback** is an experimental option on macOS 14.2 or later.
  Allow system audio recording. Local playback resumes after capture stops.
- **AAC audio**: compresses the sound (about 11× less data) at the cost of ~40–50 ms more delay.
- **Drive**, **Smart card**, **Camera**, **Microphone**: see
  [Bringing your devices along](#bringing-your-devices-along). The client has to share each one
  too.

### Advanced

![The Advanced section](images/manual/settings-advanced.png)

- **Keyboard layout**: picked automatically from the client's keyboard; choose one only if it
  guesses wrong. The Mac's own keyboard setting is never changed.
- **Modifier key positions** offers standard Windows/Alt mapping, a left-side
  swap or a both-side swap. The latter can change AltGr behavior.
- **Use Ctrl+C/V and other Windows editing shortcuts** means Windows habits (Ctrl+C, Ctrl+V, Ctrl+Z…) work as their Mac equivalents.
  Terminals are left alone, so Ctrl+C still stops a program there; add apps with an embedded
  terminal (such as VS Code) to the exception list.
- **Reverse scroll direction**: if scrolling comes out backwards.
- **Cursor pointer scale**: enlarges the forwarded cursor (with an exact hotspot) when a client
  upscales a fixed desktop resolution while drawing the pointer at 1:1 device pixels.
- **App switching**: Option+Tab to switch apps (for clients that don't pass the Windows key), Option+Q
  to quit, an on-screen app switcher, and un-minimizing with Cmd+Tab.
- **UDP multitransport**: lets mstsc on the same network use a UDP connection for sound, which
  copes better with a busy link. *Move video onto UDP* is experimental. Slow links (VPNs) stay on
  TCP automatically, and other clients ignore it. Turning on *Move video onto UDP* enables
  H.264. Turning off H.264 also turns off video migration and leaves the UDP tunnel enabled
  if it was already on.
- **Live statistics endpoint** is off by default. It makes runtime information
  available to the server account via `~/Library/Application Support/macrdp/stats.sock`.
  Upgrade both apps together when switching from the older TCP endpoint.
- **Accept connections from a local relay**: for a tunnel or reverse proxy running on this Mac. It
  forwards connections through a private socket and tells macrdp each client's real address, so
  sign-in limits and the audit log see the actual client rather than the Mac itself. Leave it off
  unless your relay's instructions ask for it. Setting one up, with an HAProxy example:
  [The local relay socket](relay-socket.md).
- **Extra flags**, **Edit config.env Directly…**, **Open Logs**: for settings not in the window,
  and for troubleshooting (see [Configuration](configuration.md) for every option).
- **Permissions** shows the server's Screen Recording and Accessibility status.
  **Refresh Status** checks again without prompting. **Setup Guide…** opens the
  [step-by-step instructions](#first-start) and the app icon you can drag into System Settings.
  Full Disk Access is optional for sharing protected files from the Mac.

## Common setups

**A Mac you also use in person.** Display: *Headless virtual display* on, *Keep local screen on*,
*Move windows to the remote session* and *Make the remote display the main one* on. You get your
windows, Dock and menu bar remotely; when you leave, everything comes back to the Mac's screen.

**An unattended Mac (a Mac mini in a cupboard, say).** Use **Set Up Remote Desktop Preset** in
Connection, or: *Headless virtual display* on and *Blank (lockable)*. Turn on *Lock while away* if
the Mac could be reached by someone in person. Keep it on power, with the lid open if it's a
laptop: a sleeping Mac doesn't answer connections, and macOS won't stay awake on battery or with
the lid closed (see [Troubleshooting](#troubleshooting)).

**Connecting over a VPN.** Keep *Adaptive bitrate* on. If video is choppy, lower the bitrate
ceiling in Media, or turn off the client's Retina option.

**Several monitors.** Turn on *Use all of the client's monitors*, and in the client choose
"Use all my monitors" (mstsc) or multiple displays (Windows App). Still experimental: a
resolution change takes a few seconds to appear. In mstsc, turn **Smart sizing** off (the window's
system menu): with it on, the session can come up squeezed into one monitor's width.

## Bringing your devices along

Each device needs its switch on in [Media](#media) **and** sharing turned on in the client, set
before you connect. In mstsc that's **Show Options › Local Resources**; in the Windows App, the
PC's **Edit › Devices & Audio** (names vary a little by platform).

| Device | In macrdp | In the client | On the Mac |
|---|---|---|---|
| **Clipboard** | always on | Clipboard | text, images, rich text and files, both ways |
| **Sound** | always on | Play on this computer | the Mac's sound plays on the client |
| **Drives** | Drive redirection | Drives (pick which) | a volume in Finder, read-write |
| **Microphone** | Microphone redirection + **Install macrdp Microphone…** once | Record from this computer | **Remote Microphone** in FaceTime, Zoom… |
| **Webcam** | Camera redirection + **Enable macrdp Camera…** once | Video capture devices | **Remote Camera** in FaceTime, Photo Booth, Zoom… |
| **Smart card** | Smart-card redirection + **Install Smart-Card Handler…** once | Smart cards | usable by Mac apps that support smart cards |

Notes:
- **Microphone**: installing the driver needs an administrator password and restarts the Mac's
  sound system briefly. While a session is using it, other user accounts on the same Mac could
  listen in. **FreeRDP on macOS** needs `/microphone:sys:mac,channel:2`: its Mac microphone only
  records in stereo, and with plain `/microphone` it gives up without an error (a FreeRDP bug,
  [FreeRDP#14489](https://github.com/FreeRDP/FreeRDP/issues/14489), fixed in FreeRDP releases after
  3.34.1; with such a release plain `/microphone` works). macOS also asks once whether
  the app that started FreeRDP (e.g. Terminal) may use the microphone.
  Install the current driver to use **Show only during a session** in **Media**.
  When enabled, Remote Microphone appears while the client shares its microphone
  or a Mac app still records from it. It disappears a few seconds after both stop.
  You can change its name even while it is hidden. Reopen an app if it caches
  the list of devices.
- **Webcam** needs one-time approval for the controller’s camera extension.
  Open **System Settings › General › Login Items & Extensions** and find
  **macrdpController** under camera or media extensions. Approve it when macOS
  asks. See [Camera activation](camera-extension-setup.md#activate-and-verify-on-the-target-mac).
- In **Media**, edit **Camera name** or **Microphone name**, then click
  **Save name**. Close apps using the camera and stop incoming video first.
  Reopen apps that cached the old name. **Reset to default** restores the names
  in the table. The change applies to all local accounts and keeps the server
  running.
- **Smart card**: macOS only loads the handler when a particular USB device is plugged in, so an
  unattended Mac needs one left attached. See [Smart-card redirection](smart-card-redirection.md).
  For upgrades to handler protocol 2, click **Update Smart-Card Handler…**
  when prompted. A USB trigger device is still needed for the handler.
- Generic USB forwarding requires a separate server entitlement. The standard
  fork archive uses the camera and microphone channels for those devices.
  If mstsc shows a grey webcam picture, clear the camera under **Other supported
  RemoteFX USB devices**, select it under **Video capture devices** and reconnect.

## Keyboard and shortcuts

On a Windows keyboard, the Mac's **Cmd** key is the **Windows key**.

| Keys | What they do |
|---|---|
| **Win+Tab** (Cmd+Tab) | Switch apps; also **Option+Tab** with the App switching option on |
| **Win+\`** | Switch windows of the current app |
| **Win+Space** | Spotlight |
| **Win+Shift+3 / 4 / 5** | Screenshots |
| **Ctrl+Alt+G** | Bring windows that ended up off the remote display onto it |
| **Ctrl+Alt+Shift+R** | Refresh the picture and resync the sound, without reconnecting |

> **mstsc:** if Win+Tab does nothing, set **Local Resources › Keyboard › Apply Windows key
> combinations** to **On the remote computer** (or use full screen). Otherwise Windows keeps
> Win+Tab for itself.

## Troubleshooting

**The client can't connect.**
- Is the server running? The menu-bar icon is dimmed when it isn't; choose **Start**.
- Is **Allow connections from the network** on (Connection)?
- Is the Mac asleep? A sleeping Mac doesn't answer. macrdp keeps it awake while it runs, but on
  battery, or a laptop with its lid closed, macOS sleeps anyway. Keep it on power with the lid
  open, or attach an external display.
- After a reboot, has someone logged in? (See [First start](#first-start).)
- mstsc says *"the user account is not authorized for remote login"*: check Screen Recording
  permission first (Advanced › Permissions).

**The screen stays black after connecting.** macrdp detects this with mstsc and recovers by
itself within a few seconds. If it doesn't, press **Ctrl+Alt+Shift+R**, or close and reopen the
client.

**Video is choppy or slow.** Over a VPN, lower the bitrate (Media) or turn off the client's
Retina option. Heavy work on the Mac itself (a big compile, for instance) also slows the session.

**Sessions get choppier over days on a Mac whose monitor is switched off.** A monitor that is off but
still plugged in can leave macOS's color service busy around the clock. Unplug the monitor (or keep
it on), then see [this note](macos-gotchas.md) for the one-time cleanup.

**The sound stopped, or lags behind the picture.** Press **Ctrl+Alt+Shift+R**.

**With several monitors, the whole desktop is squeezed into the middle.** mstsc's **Smart
sizing** is on and scaled the session into a one-monitor window. Turn Smart sizing off (the
window's system menu, then save the connection), or for now restore the window and maximize it.

**mstsc shows scrollbars, or the desktop doesn't resize when you maximize the window or move it
to another monitor.** mstsc saved a fixed size the last time it was closed while windowed. In
mstsc's **Display** tab, move the size slider back to **Full Screen**, then connect.

**Some windows are missing.** Press **Ctrl+Alt+G** to bring them onto the remote display.

**Keys type the wrong characters.** Pick your keyboard layout in Advanced, or check the client's
keyboard setting.

**Something else.** **Open Logs** (Advanced) shows what the server did; please include the
relevant lines when you [report an issue](https://github.com/zhangyxXyz/macrdp/issues).

## Updating and removing macrdp

**Update.** Stop the server and quit the controller. Replace both apps with the
new fork release, open **macrdpController** and start the server. Your settings
are stored separately. Recheck the server's Screen Recording and Accessibility
grants, especially after changing the signing identity. Accept any required
camera extension or driver update before testing a new RDP connection.

**Remove**

1. Stop the server. If installed, use **Remove…** in Media to uninstall the
   microphone driver. To remove the smart-card handler, run
   `/Applications/macrdp.app/Contents/Resources/install-ifd-handler.sh --uninstall`.
2. Quit the controller. Remove the background item with
   `launchctl bootout gui/$UID/com.clintcan.macrdp` and delete
   `~/Library/LaunchAgents/com.clintcan.macrdp.plist`.
3. Move both applications to the Trash in Finder. Follow macOS prompts to
   remove the controller’s camera extension.
4. Optionally remove settings and certificates in
   `~/Library/Application Support/macrdp` and the `macrdp` password item
   in Keychain Access.

---

*To regenerate the screenshots, run `macrdptray --render-screenshots docs/images/manual`
for the settings window. For the guide, run the packaged controller's
`macrdptray --render-setup docs/images/manual` with the server app alongside the controller.*
