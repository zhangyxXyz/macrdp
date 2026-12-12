# Local server changes

This is ironrdp-server 0.14.0 from clintcan/IronRDP commit
`1977020023ba4ce8cbfb9322d1b56bc78cee983d`. Shared changes are documented in
`../../docs/ironrdp-divergences.md`. The local manifest uses adjacent copies of
ironrdp-acceptor, ironrdp-cliprdr and macrdp-rdpeudp. For standalone authentication
patches see `../AUTH-SECURITY.md`.

- Notify the connection handler once the TCP or combined source is ready. When capture
  deliberately ends, send the disconnect reason to clients supporting error info.
- Use the upstream connection-scoped channel state, network detection hooks and
  five-second clipboard maintenance. Legacy surface markers bracket changed
  bitmap regions when detection and the required capabilities are enabled.
  Reactivation accepts a late frame ACK only after negotiating those markers.
- Guard clipboard work and lease ownership against session retirement at
  dispatch. A queued write owns its producer permit until completion or drop.
  Dispatch up to 32 events at a time and preserve clipboard priority and order.
  Install immutable file snapshots with their descriptors in one dispatch.
- Use upstream serialized display outputs. Consume only the latest layout in a
  batch and keep layout handling scoped to the current connection.

Run `cargo test --manifest-path vendor/ironrdp-server/Cargo.toml --lib --features egfx,multitransport,nscodec`
from the project root for the server tests.
