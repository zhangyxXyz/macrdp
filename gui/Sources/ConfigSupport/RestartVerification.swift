import Foundation

/// A launchd PID can belong to a process blocked on credentials. Verify that
/// the new instance has bound TCP without opening a live RDP connection.
public enum RestartVerification: Equatable {
    case ready, permissionRequired, listeningOnly

    public static func wait(
        previousPID: Int?, config: [String: String], revision: String,
        pid: () throws -> Int?, snapshot: () -> DisplaySnapshot?,
        listening: (Int, UInt16) throws -> Bool,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) throws -> Self {
        let deadline = now() + ServiceTiming.startupVerificationTimeout
        let stats = parseConfigBool(config["STATS_ENDPOINT"] ?? "") == true
        let flags = try ExtraFlags(config["EXTRA_FLAGS"] ?? "")
        let bind = config["BIND"] ?? flags.value("--bind") ?? "127.0.0.1:3390"
        var problem = "The server did not start a new process."
        var first = true
        while now() < deadline {
            if !first { pause(0.2) }
            first = false
            guard let current = try pid(), current != previousPID else { continue }

            var outcome = Self.listeningOnly
            var reported: Bool?
            if stats {
                guard let status = snapshot(), status.pid == current, status.revision == revision else {
                    problem = "Could not verify the new process and configuration through the status endpoint."
                    continue
                }
                switch status.startup["phase"] as? String {
                case "failed": throw ConfigError.invalid("The server reported a startup failure.")
                case "ready": outcome = .ready
                case "permission_required": outcome = .permissionRequired
                default:
                    problem = "The server is still starting."
                    continue
                }
                // Permission status can be known before the socket is bound.
                reported = status.startup["listening"] as? Bool
            }

            let bound: Bool
            if let reported {
                bound = reported
            } else {
                // Statistics disabled, or an older schema-2 server.
                guard let colon = bind.lastIndex(of: ":"),
                      let port = UInt16(bind[bind.index(after: colon)...]), port > 0 else {
                    throw ConfigError.invalid("Cannot verify the configured TCP port.")
                }
                bound = try listening(current, port)
            }
            guard bound else {
                problem = "The new process did not start listening on the configured TCP port."
                continue
            }
            guard try pid() == current else {
                problem = "The server restarted during verification."
                continue
            }
            return outcome
        }
        throw ConfigError.invalid(problem + " See the server log for details.")
    }
}
