# Local acceptor changes

This is ironrdp-acceptor 0.12.0 from clintcan/IronRDP commit
`8bc276bb72ead2a8d7e4a11b8ed250e109a094dd`. The shared changes are documented in
`../../docs/ironrdp-divergences.md`. See `../AUTH-SECURITY.md` for the standalone
authentication patches.

The server enables delayed network-detection replies on the negotiated message
channel for clients supporting detection. On reactivation it also permits delayed
frame acknowledgements only on the I/O channel and only after negotiating legacy
surface markers. Neither response replaces Confirm Active or the synchronization
PDU. The upstream connect-time hook owns detection and multitransport setup.

Run `cargo test --manifest-path vendor/ironrdp-acceptor/Cargo.toml --lib` from
the project root. The late-frame tests include wrong-channel and disabled cases.
