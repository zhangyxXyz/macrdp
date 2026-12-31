# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

> Layout note: this file is a lean index. The rules-and-gotchas docs are pulled in via
> `@import` below and load every session; the reference docs load ON DEMAND — read the
> matching one before working in its area. Keep each topic file self-contained and add
> new long-form material to the matching file rather than growing this one.
> - `@docs/macos-gotchas.md` — TCC, CGVirtualDisplay, QoS, activation (always loaded)
> - `@docs/known-quirks.md` — hard-won client/codec/audio behavioural notes (always loaded)
> - `@docs/conventions.md` — conventions worth keeping when adding code (always loaded)
> - `docs/user-manual.md` — the user-facing manual (install, connect, every controller setting with
>   screenshots, troubleshooting). **When the controller's settings window changes, regenerate its
>   screenshots** (`gui/.build/release/macrdptray --render-screenshots docs/images/manual`, drawn
>   offscreen from a sample config) **and update the manual's text.**
> - `docs/features.md` — what works today, per-feature caveats. Read before changing or
>   describing a feature's behaviour.
> - `docs/architecture.md` — module map + cross-cutting design (TLS, auth, session and
>   process model, audio rate). Read before adding a module or touching a cross-cutting path.
> - `docs/cli.md` — build/run/test commands, the full CLI flag + env-var reference.
>   Read before adding or changing a flag, or when a command/tunable is needed.
> - `docs/oss-rdp-server-comparison.md` — the verified evidence behind the "first OSS
>   RDP server to…" claims (and what NOT to claim). Read before repeating any of them.
> - `docs/ironrdp-divergences.md` — macrdp's divergences in the `ironrdp-*` crates, which
>   come from clintcan/IronRDP (branch `macrdp-fc998f1c`). Read before changing an IronRDP crate.

## Status

**Fork v1.1.0-dev** integrates selected fixes through upstream `6a73002` (v1.0.2).
Keep #415 pending. Idle virtual displays are retired by the lease coordinator.
Keep virtual display creation behind authentication. This fork does not enable
upstream `deferred_setup`. Configuration validation, display recovery and
device naming have fork-specific tests and UI paths. The service
checks physical output after the last virtual display disappears. For live
verification, check active hardware modes and layout on every expected panel.
Virtual copies can retain the same serial numbers and bounds.

During upstream merges, keep upstream implementations and tests where behavior
matches. Keep fork changes narrow and document the regression they prevent.

For release cuts, add a standalone `## vMAJOR.MINOR.PATCH-dev` heading to `CHANGELOG.md`
and update `docs/release-history.md` and this status. Keep the READMEs focused
on features, setup and the relationship between branches. Refresh
`README_UPSTREAM.md` from the synced upstream revision. For v1.1.0-dev both apps are built and signed locally. The v0 tag workflow
uses the tag-restricted `release-signing` environment to sign and notarize the
server and controller, including the embedded camera extension. Check both
bundles, provenance and checksums after downloading the draft. The historical
upstream `-usb` DMG instructions apply to upstream packages only.

## Before you call a change "live"

- **`/Applications/macrdp.app` is not `target/release/macrdp`.** Restarting the LaunchAgent
  re-launches the *installed* bundle; it never rebuilds. And a quiet startup proves
  nothing, because a stale binary may ignore unknown keys in `config.env`. Rebuild, verify and watch the log using the steps in `docs/cli.md`
  ("Deploying a change to the installed bundle").
- **Synthetic-input bugs: ask the user what they *saw*.** The log often records only a
  pass/fail outcome. Five different auto-unlock failures logged identically; "the field
  shook" or "one dot short" is what found the causes.
- **Connect-edge features need a real disconnect + reconnect to test.** Auto-unlock,
  restore-windows and the connect-time gather run on the session watcher's 0→1 edge;
  locking and unlocking inside a session that stays open never runs them.

## Project goal

A native RDP server for macOS written in Rust on top of [`ironrdp`](https://github.com/Devolutions/IronRDP). Functionally analogous to `xrdp` on Linux: Windows / cross-platform RDP clients connect to the Mac and see its desktop, with keyboard/mouse forwarded back.

Not a client, not a VNC bridge, not a proxy — the server terminates the RDP protocol itself and renders/feeds the local macOS session.

@docs/macos-gotchas.md

@docs/known-quirks.md

@docs/conventions.md
