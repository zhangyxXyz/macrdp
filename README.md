# macrdp

**English** · [简体中文](README_CN.md) · [Download for Apple Silicon](https://github.com/zhangyxXyz/macrdp/releases) · [Changelog](CHANGELOG.md)

Connect to your Mac from Windows App, Remote Desktop Connection (mstsc) or
FreeRDP. macrdp is a native macOS RDP server built with Rust and
[IronRDP](https://github.com/Devolutions/IronRDP). It shares the desktop of
the logged-in Mac user, so someone must log in once after a reboot.

## Features

<a name="virtual-display-lifetime"></a>

**Displays.** Share a physical screen or use a headless virtual display with
fixed or client-controlled resolution and HiDPI scaling. The server creates
the virtual display after authentication and restores the physical layout
after the last client disconnects.

**Files and media.** Copy text, images and files between computers, redirect
drives and play Mac audio on the client. In **Media**, set up and name the
remote camera and microphone. Enable device redirection in your client too.

<a name="modifier-positions-and-ctrl-shortcut-compatibility"></a>

**Controls.** The menu-bar controller supports English, Simplified and
Traditional Chinese, and Japanese. It validates settings and shows the active session. Configure Windows/Alt key positions and Ctrl editing
shortcuts independently.

<a name="locked-connections-and-disconnect-locking"></a>

**Locking.** In Detach mode, optional disconnect locking confirms the Mac
is locked before restoring its screens. Automatic unlock is a separate option
that also unlocks the local desktop.

## Quick start

1. On Apple Silicon with macOS 14 or later, download the ZIP from this fork's
   [releases](https://github.com/zhangyxXyz/macrdp/releases). Move both signed,
   notarized apps, `macrdp.app` and `macrdpController.app`, to `/Applications`.
2. Open **macrdpController** and follow the setup guide to start the server
   and grant **macrdp** Screen Recording and Accessibility.
3. Under **Connection**, enable **Allow connections from the network** and
   select **Apply & restart**. Connect to `<Mac address>:3390` with your Mac
   account's short name and password.

<a name="production-readiness"></a>

Use a trusted LAN or VPN. Keep the RDP port off the public internet.

## Branches

This fork tracks [clintcan/macrdp](https://github.com/clintcan/macrdp).
`main` mirrors `upstream/main`. The default branch, `dev`, integrates upstream
changes with this fork's display, clipboard, media and controller features.
Development releases use `vMAJOR.MINOR.PATCH-dev` tags. See the [upstream README](README_UPSTREAM.md)
for the original project.

## Documentation

[User manual](docs/user-manual.md) · [Display settings](docs/display-settings.md) ·
[Configuration](docs/configuration.md) · [CLI and build](docs/cli.md) ·
[Camera setup](docs/camera-extension-setup.md) · [Release signing](docs/release-signing.md)

Licensed under [MIT](LICENSE-MIT) or [Apache 2.0](LICENSE-APACHE).
