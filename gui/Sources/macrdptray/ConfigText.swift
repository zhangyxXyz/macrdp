import ConfigSupport

/// Where the server reads the account password, by the server's rule
/// (`src/main.rs`, the USERNAME / PASSWORD_FILE / USE_KEYCHAIN keys).
/// Flags in EXTRA_FLAGS aren't considered.
enum PasswordSource: Equatable {
    /// The login Keychain, item "macrdp" under this account.
    case keychain(account: String)
    /// A file the user keeps (PASSWORD_FILE); the server re-reads it while
    /// it waits for a valid password.
    case file(path: String)
    /// PASSWORD_FILE with USE_KEYCHAIN=1: the server refuses to start.
    case conflict
    /// Neither (USE_KEYCHAIN=0): a terminal prompt or a flag.
    case other
}

func configPasswordSource(_ cfg: [String: String], user: String) -> PasswordSource {
    let file = cfg["PASSWORD_FILE"].flatMap { $0.isEmpty ? nil : $0 }
    let keychain = parseConfigBool(cfg["USE_KEYCHAIN"] ?? "") ?? (file == nil)
    let account = cfg["USERNAME"].flatMap { $0.isEmpty ? nil : $0 } ?? user
    switch (file, keychain) {
    case (let path?, false): return .file(path: path)
    case (.some, true): return .conflict
    case (nil, true): return .keychain(account: account)
    case (nil, false): return .other
    }
}
