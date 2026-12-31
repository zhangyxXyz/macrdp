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

    /// A failed launchctl query must not silently turn an Apply into Save.
    func configurationPID() throws -> Int? {
        let (code, output) = try runConfigurationCommand("/bin/launchctl", ["print", service], timeout: 2)
        let text = String(decoding: output, as: UTF8.self)
        if code == 113 || text.contains("Could not find service") { return nil }
        guard code == 0 else { throw ConfigError.invalid("Could not inspect the server process.") }
        return LaunchAgentStartup.pid(in: text)
    }

    func restartAndVerifyConfiguration() throws -> RestartVerification {
        let expected = try validateConfiguration(configURL)
        let cfg = try ConfigDocument(data: Data(contentsOf: configURL)).values
        let oldPID = try configurationPID()
        let (code, output) = try runConfigurationCommand("/bin/launchctl", ["kickstart", "-k", service], timeout: ServiceTiming.restartCommandTimeout)
        guard code == 0 else { throw ConfigError.invalid("Restart failed: \(String(decoding: output, as: UTF8.self))") }
        // Allow a full startup window after waiting for the previous process to clean up.
        return try RestartVerification.wait(
            previousPID: oldPID, config: cfg, revision: expected.revision,
            pid: configurationPID, snapshot: { try? self.displaySnapshot(config: cfg) },
            listening: { pid, port in
                let (code, data) = try self.runConfigurationCommand("/usr/sbin/lsof", [
                    "-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:LISTEN", "-Fp"
                ], timeout: 2)
                if code == 1 && data.isEmpty { return false }
                guard code == 0 else { throw ConfigError.invalid("Could not inspect the server's TCP listener.") }
                return String(decoding: data, as: UTF8.self).split(separator: "\n").contains("p\(pid)")
            })
    }
}
