import AppKit
import ConfigSupport

extension AppController {
    var configurationBinary: URL? {
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let args = plist["ProgramArguments"] as? [String], let path = args.first {
            return URL(fileURLWithPath: path)
        }
        return locateServerApp()?.appendingPathComponent("Contents/MacOS/macrdp")
    }

    func runConfigurationCommand(_ path: String, _ args: [String], timeout: TimeInterval = 8) throws -> (Int32, Data) {
        try ConfigurationCommand.run(path, args, timeout: timeout)
    }

    func serverCapabilities() throws -> ServerCapabilities {
        guard let binary = configurationBinary else { throw ConfigError.invalid("macrdp server not found.") }
        let (code, data) = try runConfigurationCommand(binary.path, ["--capabilities"])
        guard code == 0 else { throw ConfigError.invalid("This server cannot validate these settings. Update the server before editing them here.") }
        return try ServerCapabilities(data: data)
    }

    func validateConfiguration(_ url: URL) throws -> ConfigValidation {
        guard let binary = configurationBinary else { throw ConfigError.invalid("macrdp server not found.") }
        let (code, data) = try runConfigurationCommand(binary.path, ["--check-config", url.path])
        let validation = try ConfigValidation(data: data)
        guard code == 0 else { throw ConfigError.invalid("Configuration validation exited with code \(code).") }
        return validation
    }

    func displaySnapshot(config: [String: String]? = nil) throws -> DisplaySnapshot {
        let cfg = config ?? readConfig()
        guard parseConfigBool(cfg["STATS_ENDPOINT"] ?? "") == true else {
            throw ConfigError.invalid("Display status unavailable: enable Live statistics endpoint in Advanced.")
        }
        // Read the user-private socket directly, without passing the path through a shell.
        let socket = configURL.deletingLastPathComponent().appendingPathComponent("stats.sock").path
        let (code, data) = try runConfigurationCommand("/usr/bin/nc", ["-U", "-w", "1", socket], timeout: 2)
        guard code == 0 else { throw ConfigError.invalid("Display status unavailable: the local endpoint is not responding.") }
        return try DisplaySnapshot(data: data)
    }

    /// Runs only after candidate validation and atomic replacement. It never authenticates
    /// as an RDP user or sends RDP traffic. A listening port alone is not display readiness.
    func restartAndVerifyConfiguration() throws -> String {
        let expected = try validateConfiguration(configURL)
        let cfg = readConfig()
        let oldPID = agentState().pid
        let (code, output) = try runConfigurationCommand("/bin/launchctl", ["kickstart", "-k", service], timeout: ServiceTiming.restartCommandTimeout)
        guard code == 0 else { throw ConfigError.invalid("Restart failed: \(String(decoding: output, as: UTF8.self))") }
        // kickstart waits for old-process cleanup; only now start the new-process budget.
        let deadline = Date().addingTimeInterval(ServiceTiming.startupVerificationTimeout)
        var stablePID: Int?
        var stableSince = Date()
        var lastStatus = "Server did not start."
        while Date() < deadline {
            let pid = agentState().pid
            if let pid = pid, pid != oldPID {
                if stablePID != pid { stablePID = pid; stableSince = Date() }
                if parseConfigBool(cfg["STATS_ENDPOINT"] ?? "") == true {
                    if let snapshot = try? displaySnapshot(config: cfg), snapshot.pid == pid,
                       snapshot.revision == expected.revision {
                        switch snapshot.startup["phase"] as? String {
                        case "ready": return "Settings saved; server startup verified. Remote display is verified separately after connection."
                        case "permission_required": return "Settings saved; server restarted, but screen recording or accessibility permission is required."
                        case "failed": throw ConfigError.invalid("Server reported startup failure.")
                        default: lastStatus = "Server is still starting."
                        }
                    } else { lastStatus = "Could not verify the new process and configuration through its status endpoint." }
                } else if Date().timeIntervalSince(stableSince) >= 1 {
                    return "Settings saved; process restarted. Runtime display unverified (statistics endpoint is off)."
                }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw ConfigError.invalid(lastStatus + " See server logs for details.")
    }
}
