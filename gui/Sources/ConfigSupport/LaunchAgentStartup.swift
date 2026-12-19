import Foundation

/// launchctl bootout returns before the job has necessarily left its domain.
/// Keep command execution and time injectable so tests never touch launchd.
public enum LaunchAgentStartup {
    public static func pid(in description: String) -> Int? {
        for line in description.split(separator: "\n") {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("pid = "), let pid = Int(field.dropFirst(6)), pid > 0 { return pid }
        }
        return nil
    }

    public static func start(
        domain: String, label: String, plist: String, changed: Bool,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        run: ([String]) throws -> (Int32, String)
    ) throws {
        let service = "\(domain)/\(label)"
        func state() throws -> String? {
            let (code, text) = try run(["print", service])
            if code == 0 { return text }
            // Other print failures (e.g. access denied) do not establish absence.
            if code == 113 || text.contains("Could not find service") { return nil }
            throw ConfigError.invalid("Could not inspect \(service) (launchctl print exited \(code)).")
        }
        func checked(_ arguments: [String]) throws {
            let (code, _) = try run(arguments)
            guard code == 0 else {
                throw ConfigError.invalid("launchctl \(arguments[0]) failed for \(service) (exit \(code)).")
            }
        }

        let previous = try state()
        let oldPID = previous.flatMap { pid(in: $0) }
        if let previous, !changed && !previous.contains("spawn type = daemon") {
            // Only a running service needs a forced restart.
            try checked(oldPID == nil ? ["kickstart", service] : ["kickstart", "-k", service])
        } else {
            if previous != nil {
                try checked(["bootout", service])
                let deadline = now() + ServiceTiming.restartCommandTimeout
                while try state() != nil {
                    guard now() < deadline else {
                        throw ConfigError.invalid("Timed out waiting for launchd to unload \(service).")
                    }
                    pause(0.2)
                }
            }
            try checked(["enable", service])
            // EIO can persist briefly even after print first reports the job absent.
            for attempt in 1...5 {
                let (code, _) = try run(["bootstrap", domain, plist])
                if code == 0 { break }
                guard code == 5, attempt < 5 else {
                    throw ConfigError.invalid("launchctl bootstrap failed for \(service) (exit \(code)).")
                }
                pause(0.5)
            }
            // RunAtLoad + KeepAlive already start the new job. A second kickstart
            // would immediately kill that process during its startup checks.
        }

        let deadline = now() + ServiceTiming.startupVerificationTimeout
        repeat {
            if let current = try state(), let newPID = pid(in: current), newPID != oldPID {
                return
            }
            pause(0.2)
        } while now() < deadline
        throw ConfigError.invalid("launchd did not report a new running process for \(service).")
    }
}
