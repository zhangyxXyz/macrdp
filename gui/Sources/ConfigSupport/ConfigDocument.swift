import Foundation

/// The same plain key=value grammar as the server; never shell-evaluate a file.
public struct ConfigDocument {
    public let data: Data
    public let values: [String: String]
    private let lines: [String]
    private let endings: [Character]

    public init(data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConfigError.invalid("Configuration must be UTF-8.")
        }
        self.data = data
        self.lines = configLines(text)
        self.endings = text.filter { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }.map { $0 }
        var values: [String: String] = [:]
        for line in lines {
            if let (key, raw) = configKeyValue(line) { values[key] = configTextValue(raw) }
        }
        self.values = values
    }

    /// Only changed keys are normalized; comments and unrelated/unknown keys stay intact.
    /// All occurrences of a changed key are replaced by one authoritative assignment.
    public func replacing(_ changes: [String: String]) throws -> Data {
        // Check scalars, not Character boundaries: Swift treats CRLF as one grapheme.
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        for (key, value) in changes {
            guard !key.isEmpty, !key.contains("="),
                  !key.contains(where: { $0.isWhitespace }),
                  key.rangeOfCharacter(from: forbidden) == nil,
                  value.rangeOfCharacter(from: forbidden) == nil else {
                throw ConfigError.invalid("Invalid key or control character in setting: \(key)")
            }
        }
        // A HAL device UID is opaque. In particular, " #2" may be part of
        // the UID, even though the config grammar reads it as a comment.
        var changes = changes
        if let uid = changes["AUDIO_OUTPUT_UID"] {
            let options = [uid, "'\(uid)'", "\"\(uid)\""]
            guard let literal = options.first(where: {
                configTextValue($0.trimmingCharacters(in: .whitespaces)) == uid
            }) else { throw ConfigError.invalid("Cannot represent this audio device UID in config.env.") }
            changes["AUDIO_OUTPUT_UID"] = literal
        }
        // Replace the effective (last) assignment, removing duplicates of changed
        // keys. Preserve unrelated lines, including their original line endings.
        var result = ""
        var last: [String: Int] = [:]
        for (i, raw) in lines.enumerated() {
            if let (key, _) = configKeyValue(raw) { last[key] = i }
        }
        for (i, raw) in lines.enumerated() {
            if let (key, _) = configKeyValue(raw), let value = changes[key] {
                guard last[key] == i else { continue }
                result += "\(key)=\(value)"
            } else { result += raw }
            if i < endings.count { result.append(endings[i]) }
        }
        if let end = result.last, !end.isNewline { result.append("\n") }
        for key in changes.keys.sorted() where last[key] == nil {
            result += "\(key)=\(changes[key]!)\n"
        }
        return Data(result.utf8)
    }
}

/// The timeout shown in the controller's unsaved draft. Advanced flags may
/// supply this option on their own; a dedicated value would conflict on Apply.
public struct DisplayWakeTimeout {
    public let selection: String
    public let suppliedByExtraFlags: Bool

    public init(config: [String: String]) {
        let flag = "--display-wake-timeout-secs"
        let flags = try? ExtraFlags(config["EXTRA_FLAGS"] ?? "")
        suppliedByExtraFlags = flags?.contains(flag) == true
        let configured = config["DISPLAY_WAKE_TIMEOUT_SECS"] ?? ""
        let value = configured.isEmpty ? (flags?.value(flag) ?? "3") : configured
        selection = Int(value).map(String.init) ?? value
    }
}

public enum ConfigError: LocalizedError {
    case invalid(String)
    case externalChange
    case activationFailed(String, rollback: String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        case .externalChange: return "Configuration changed outside this window. Reload before applying."
        case .activationFailed(let message, let rollback):
            return "New settings could not be verified: \(message)\n\(rollback)"
        }
    }
}

public enum ConfigTransaction {
    /// Create sensitive content with restrictive permissions from the first byte.
    private static func privateFile(_ data: Data, at url: URL, permissions: Int) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(permissions & 0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func atomicPrivateWrite(_ data: Data, to url: URL, permissions: Int) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".macrdp-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try privateFile(data, at: temp, permissions: permissions)
        guard rename(temp.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
    /// Validate a private candidate before replacing the live file once. Activation is
    /// injectable, so tests never restart a service. A failed activation restores the exact
    /// previous bytes and invokes activation again for that configuration.
    @discardableResult
    public static func apply(url: URL, expected: Data, changes: [String: String],
                             validate: (URL) throws -> Void,
                             activate: () throws -> Void) throws -> Data {
        // Serialize controller instances. Ordinary editors do not take this lock,
        // so compare the live bytes again immediately before each replacement.
        let lockURL = url.deletingLastPathComponent().appendingPathComponent(".macrdp-config.lock")
        let lock = open(lockURL.path, O_WRONLY | O_CREAT | O_NOFOLLOW, mode_t(0o600))
        guard lock >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { flock(lock, LOCK_UN); close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw ConfigError.invalid("Another controller is applying settings. Retry after it finishes.")
        }
        let old = try Data(contentsOf: url)
        guard old == expected else { throw ConfigError.externalChange }
        let candidate = try ConfigDocument(data: old).replacing(changes)
        let fm = FileManager.default
        let permissions = (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
        let staged = url.deletingLastPathComponent().appendingPathComponent(".macrdp-candidate-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staged) }
        try privateFile(candidate, at: staged, permissions: permissions)
        try validate(staged)
        guard try Data(contentsOf: url) == expected else { throw ConfigError.externalChange }
        // Keep a disk recovery copy even if activation or rollback is interrupted.
        let recovery = url.appendingPathExtension("previous")
        try atomicPrivateWrite(old, to: recovery, permissions: permissions)
        guard try Data(contentsOf: url) == expected else { throw ConfigError.externalChange }
        // POSIX rename is atomic on this filesystem and preserves staged permissions.
        guard rename(staged.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do { try activate() }
        catch {
            let failure = error.localizedDescription
            guard (try? Data(contentsOf: url)) == candidate else {
                throw ConfigError.activationFailed(failure, rollback: "Configuration changed again; it was not overwritten. The previous file is at \(recovery.path).")
            }
            do {
                try atomicPrivateWrite(old, to: url, permissions: permissions)
                try activate()
            } catch {
                throw ConfigError.activationFailed(failure, rollback: "Rollback could not be verified: \(error.localizedDescription). Recovery copy: \(recovery.path)")
            }
            throw ConfigError.activationFailed(failure, rollback: "Previous configuration restored; restart completed. Check Status for runtime readiness.")
        }
        return candidate
    }
}
