import Foundation
import ConfigSupport
import DeviceNameSupport

final class ConfigDocumentTests {
    func testDeviceDisplayNames() throws {
        checkEqual(try RedirectedDeviceName.validated("  会议室 Camera ①  "), "会议室 Camera ①")
        checkEqual(RedirectedDeviceName.cameraDefault, "Remote Camera")
        checkEqual(RedirectedDeviceName.microphoneDefault, "Remote Microphone")
        let limit = String(repeating: "🎙", count: 32)
        checkEqual(try RedirectedDeviceName.validated(limit), limit)
        for invalid in ["", "   ", "A\nB", "A\0B", "\tname", "A\u{2028}B", limit + "x"] {
            checkThrows(try RedirectedDeviceName.validated(invalid))
        }
        for name in [RedirectedDeviceName.cameraDefault, RedirectedDeviceName.microphoneDefault] {
            checkEqual(try RedirectedDeviceName.validated(name), name)
        }
        let selector = RedirectedDeviceName.cameraProperty.split(separator: "_")[1].utf8
        checkEqual(selector.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }, RedirectedDeviceName.nameSelector)
    }

    var cleanup: [() -> Void] = []
    deinit { cleanup.forEach { $0() } }
    func addTeardownBlock(_ block: @escaping () -> Void) { cleanup.append(block) }
    func testServerCompatibleParsingAndChangedKeyDeduplication() throws {
        let source = "# keep\r\nexport\t VD_HIDPI='1'\r\nVD_HIDPI=\"auto\"\r\nUNKNOWN='keep me'\r\nEXTRA_FLAGS=--password secret --custom\r\n"
        let doc = try ConfigDocument(data: Data(source.utf8))
        checkEqual(doc.values["VD_HIDPI"], "auto")
        let changed = try doc.replacing(["VD_HIDPI": "0", "VD_WIDTH": "3840"])
        let roundtrip = try ConfigDocument(data: changed)
        checkEqual(roundtrip.values["VD_HIDPI"], "0")
        checkEqual(roundtrip.values["UNKNOWN"], "keep me")
        checkEqual(roundtrip.values["EXTRA_FLAGS"], "--password secret --custom")
        let text = String(decoding: changed, as: UTF8.self)
        check(text.contains("# keep\r\n"))
        check(text.contains("UNKNOWN='keep me'"))
        checkEqual(text.components(separatedBy: "VD_HIDPI=").count, 2)
        check(text.hasSuffix("\n"))
    }
    func testMixedLinesCommentsAndEscapedFlags() throws {
        let source = "\u{feff}export\tENABLE_H264=yes # note\rBIND='[::]:3390' # IPv6\r\nEXTRA_FLAGS=--label 'a # b' --bitrate 8 --folder one\\ two --cursor-scale=1.5 # note"
        let doc = try ConfigDocument(data: Data(source.utf8))
        checkEqual(doc.values["BIND"], "[::]:3390")
        checkEqual(parseConfigBool(doc.values["ENABLE_H264"] ?? ""), true)
        let flags = try ExtraFlags(doc.values["EXTRA_FLAGS"] ?? "")
        checkEqual(flags.value("--label"), "a # b")
        checkEqual(flags.value("--cursor-scale"), "1.5")
        let cleaned = flags.removing("--bitrate")
        checkEqual(cleaned, "--label 'a # b' --folder one\\ two --cursor-scale=1.5")
        let updated = try doc.replacing(["EXTRA_FLAGS": cleaned, "ENABLE_H264": "off"])
        let reread = try ConfigDocument(data: updated)
        checkEqual(parseConfigBool(reread.values["ENABLE_H264"] ?? ""), false)
        checkEqual(try ExtraFlags(reread.values["EXTRA_FLAGS"] ?? "").value("--folder"), "one two")
        checkEqual(reread.values["BIND"], "[::]:3390")
    }
    func testRejectsMultilineChanges() throws {
        let doc = try ConfigDocument(data: Data())
        for separator in ["\n", "\r", "\r\n", "\0", "\t", "\u{0085}", "\u{2028}", "\u{2029}"] {
            checkThrows(try doc.replacing(["VD_WIDTH": "3840\(separator)BIND=bad"]))
            checkThrows(try doc.replacing(["VD_WIDTH\(separator)BIND": "bad"]))
        }
    }
    private func fixture(_ body: String = "VD_WIDTH=1920\n") throws -> (URL, Data) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.env")
        let data = Data(body.utf8)
        try data.write(to: url)
        return (url, data)
    }
    func testRejectedCandidateLeavesLiveFileAndServiceUntouched() throws {
        let (url, old) = try fixture()
        var activated = false
        checkThrows(try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"0"], validate: { _ in throw ConfigError.invalid("bad") }, activate: { activated = true }))
        checkEqual(try Data(contentsOf: url), old)
        checkFalse(activated)
    }
    func testExternalChangeDuringValidationIsNotOverwritten() throws {
        let (url, old) = try fixture()
        let external = Data("VD_WIDTH=2560\n".utf8)
        checkThrows(try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"3840"], validate: { _ in try external.write(to: url) }, activate: { fail("must not restart") }))
        checkEqual(try Data(contentsOf: url), external)
    }
    func testActivationFailureRestoresExactOriginalBytes() throws {
        let (url, old) = try fixture("# preserved\nVD_WIDTH='1920'")
        var activations = 0
        checkThrows(try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"3840"], validate: { _ in }, activate: {
            activations += 1
            if activations == 1 { throw ConfigError.invalid("startup failed") }
            checkEqual(try Data(contentsOf: url), old)
        }))
        checkEqual(activations, 2)
        checkEqual(try Data(contentsOf: url), old)
    }
    func testSuccessfulTransactionWritesAllKeysAndActivatesOnce() throws {
        let (url, old) = try fixture()
        var count = 0
        try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"3840", "VD_HEIGHT":"2160"], validate: { candidate in
            checkEqual(try Data(contentsOf: url), old)
            checkEqual(try ConfigDocument(data: Data(contentsOf: candidate)).values["VD_HEIGHT"], "2160")
        }, activate: { count += 1 })
        checkEqual(count, 1)
        checkEqual(try Data(contentsOf: url.appendingPathExtension("previous")), old)
    }
    func testUneditedH264AckLimitSurvivesConfigurationApply() throws {
        let line = "H264_MAX_UNACKED_FRAMES='4'"
        let (url, old) = try fixture("# Advanced video setting, not managed by the GUI\n\(line)\nENABLE_H264=1\n")
        try ConfigTransaction.apply(url: url, expected: old, changes: ["MAP_CTRL_TO_CMD":"0"], validate: { candidate in
            let document = try ConfigDocument(data: Data(contentsOf: candidate))
            checkEqual(document.values["H264_MAX_UNACKED_FRAMES"], "4")
        }, activate: {})
        let saved = try Data(contentsOf: url)
        check(String(decoding: saved, as: UTF8.self).contains(line + "\n"))
        checkEqual(try ConfigDocument(data: saved).values["MAP_CTRL_TO_CMD"], "0")
    }
    func testRestartCommandAllowsSlowCleanupAndInspectionStillTimesOut() throws {
        // Normal dual-display restoration measured 10.5s. The old generic 8s
        // command limit would falsely roll back this successful restart.
        let (code, output) = try ConfigurationCommand.run("/bin/sleep", ["10.5"], timeout: ServiceTiming.restartCommandTimeout)
        checkEqual(code, 0)
        check(output.isEmpty)
        checkThrows(try ConfigurationCommand.run("/bin/sleep", ["2"], timeout: 0.05))
    }
    func testConfigurationCommandKeepsBoundedTailWithoutPipeDeadlock() throws {
        let (code, output) = try ConfigurationCommand.run("/usr/bin/head", ["-c", "131072", "/dev/zero"])
        checkEqual(code, 0)
        checkEqual(output.count, 65536)
        check(output.allSatisfy { $0 == 0 })
    }
    func testPrivatePermissionsAndRollbackExternalChange() throws {
        let (url, old) = try fixture()
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        let external = Data("VD_WIDTH=1600\n".utf8)
        var activations = 0
        checkThrows(try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"3840"], validate: { candidate in
            let permissions = try FileManager.default.attributesOfItem(atPath: candidate.path)[.posixPermissions] as! NSNumber
            checkEqual(permissions.intValue, 0o600)
        }, activate: {
            activations += 1
            try external.write(to: url)
            throw ConfigError.invalid("external writer changed the config")
        }))
        checkEqual(activations, 1)
        checkEqual(try Data(contentsOf: url), external)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.appendingPathExtension("previous").path)[.posixPermissions] as! NSNumber
        checkEqual(permissions.intValue, 0o600)
    }
    func testProtocolVersionsAndUnknownDisplayFields() throws {
        let capabilities = try ServerCapabilities(data: Data("{\"schema_version\":1,\"features\":[\"config_validation\"],\"supported_config_keys\":[\"RESOLUTION_POLICY\",\"LIVE_RESIZE\",\"VD_HIDPI\"]}".utf8))
        check(capabilities.canConfigureDisplay)
        checkThrows(try ServerCapabilities(data: Data("{\"schema_version\":2}".utf8)))
        checkThrows(try ConfigValidation(data: Data("{\"schema_version\":1,\"ok\":false,\"errors\":[\"conflict\"]}".utf8)))
        let display = try DisplaySnapshot(data: Data("{\"schema_version\":2,\"display\":{\"phase\":\"idle\",\"actual\":{\"backing_width\":null,\"scale_percent\":null}}}".utf8))
        checkEqual(display.dimensions("actual", width: "backing_width", height: "backing_height"), "Unknown")
        checkEqual(display.scale("actual"), "Unknown")
        checkEqual(display.pid, nil)
    }
    func testConcurrentControllerCannotReplaceCandidate() throws {
        let (url, old) = try fixture()
        try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"3840"], validate: { _ in
            checkThrows(try ConfigTransaction.apply(url: url, expected: old, changes: ["VD_WIDTH":"1600"], validate: { _ in }, activate: { fail("second controller must not restart") }))
        }, activate: {})
        checkEqual(try ConfigDocument(data: Data(contentsOf: url)).values["VD_WIDTH"], "3840")
    }
    func testExtraFlagsGroupingMatchesServerGrammar() throws {
        let flags = try ExtraFlags("'--no-client-resolution' \"--resolution-policy=fixed\" --virtual-display-hidpi 'auto' --label hello\\ world --empty ''")
        check(flags.contains("--no-client-resolution"))
        checkEqual(flags.value("--resolution-policy"), "fixed")
        checkEqual(flags.value("--virtual-display-hidpi"), "auto")
        checkEqual(flags.value("--label"), "hello world")
        checkEqual(flags.tokens.last, "")
        checkThrows(try ExtraFlags("--width '3840"))
        checkThrows(try ExtraFlags("--width 3840\\"))
    }
    // Scripted launchctl responses with a virtual monotonic clock. No service is touched.
    private let service = "gui/501/test.agent"
    private let missing = (Int32(113), "Could not find service")
    private let daemon = (Int32(0), "spawn type = daemon\n\tpid = 101\n")
    private let running = (Int32(0), "originator pid = 8\n\tpid = 202\n")
    private func simulateStartup(changed: Bool = false,
        _ command: ([String]) -> (Int32, String)) throws {
        var clock: TimeInterval = 0
        try LaunchAgentStartup.start(domain: "gui/501", label: "test.agent", plist: "/test agent.plist",
            changed: changed, now: { clock }, pause: { clock += $0 }, run: command)
    }
    func testMigrationWaitsForBootout() throws {
        var replies: [(Int32, String)] = [daemon, daemon, (0, "state = exiting"), missing,
                                         missing, (0, "state = waiting"), running]
        var commands = [[String]]()
        var attempts = 0
        try simulateStartup { args in
            commands.append(args)
            if args[0] == "print" { return replies.removeFirst() }
            if args[0] == "bootstrap" {
                attempts += 1
                if attempts == 1 { return (5, "Input/output error") }
            }
            return (0, "")
        }
        check(replies.isEmpty)
        let query = ["print", service], bootstrap = ["bootstrap", "gui/501", "/test agent.plist"]
        checkEqual(commands, [query, ["bootout", service], query, query, query, ["enable", service],
                              bootstrap, bootstrap, query, query, query])
    }
    func testExistingAgentRestartsWithoutReload() throws {
        var replies: [(Int32, String)] = [(0, "pid = 101"), (0, "pid = 101"), running]
        var commands = [[String]]()
        try simulateStartup { args in
            commands.append(args)
            return args[0] == "print" ? replies.removeFirst() : (0, "")
        }
        let query = ["print", service]
        checkEqual(commands, [query, ["kickstart", "-k", service], query, query])
        checkEqual(LaunchAgentStartup.pid(in: running.1), 202)
        checkEqual(LaunchAgentStartup.pid(in: "originator pid = 8"), nil)
    }
    func testStartupFailsClosedOnLaunchctlErrors() {
        for failed in ["print", "bootout", "enable", "bootstrap", "kickstart"] {
            var stopped = false, sawError = false
            checkThrows(try simulateStartup(changed: failed != "kickstart") { args in
                checkFalse(sawError)
                if args[0] == failed { sawError = true; return (1, "Denied") }
                if args[0] == "print" { return stopped ? missing : running }
                if args[0] == "bootout" { stopped = true }
                return (0, "")
            })
            check(sawError)
        }
    }
    func testStartupTimeoutAndFirstInstall() throws {
        checkThrows(try simulateStartup { args in
            check(["print", "bootout"].contains(args[0]))
            return args[0] == "print" ? daemon : (0, "")
        })
        checkThrows(try simulateStartup { args in
            return args[0] == "print" ? running : (0, "")
        })
        var attempts = 0
        checkThrows(try simulateStartup { args in
            if args[0] == "bootstrap" { attempts += 1; return (5, "Input/output error") }
            return args[0] == "print" ? missing : (0, "")
        })
        checkEqual(attempts, 5)
        var registered = false
        try simulateStartup { args in
            if args[0] == "print" { return registered ? running : missing }
            if args[0] == "bootstrap" { registered = true }
            return (0, "")
        }
        check(registered)
        checkThrows(try simulateStartup { args in
            return args[0] == "print" ? missing : (0, "")
        })
    }
    func testListenerVerification() throws {
        var clock = 0.0
        var current = 100
        let config = ["BIND": "[::1]:4321"]
        let result = try RestartVerification.wait(
            previousPID: 100, config: config, revision: "rev",
            pid: { current }, snapshot: { fatalError("statistics disabled") },
            listening: { pid, port in
                checkEqual(port, 4321)
                // A restarted process during lsof invalidates that observation.
                if pid == 101 { current = 102 }
                return true
            }, now: { clock }, pause: { clock += $0; if current == 100 { current += 1 } })
        checkEqual(result, .listeningOnly)
        checkEqual(current, 102)
        func failed(_ pid: Int, _ listening: Bool) throws -> RestartVerification {
            try RestartVerification.wait(
                previousPID: 100, config: ["EXTRA_FLAGS": "--bind [::]:4322"], revision: "rev",
                pid: { pid }, snapshot: { fatalError("unexpected stats") },
                listening: { _, port in
                    check(pid != 100)
                    checkEqual(port, 4322)
                    return listening
                }, now: { clock }, pause: { clock += $0 })
        }
        checkThrows(try failed(100, true))
        checkThrows(try failed(101, false))
    }

    func testListenerAndPermissionsAreIndependent() throws {
        func verify(_ phase: String, _ listening: Bool?, pid: Int = 99, revision: String = "latest",
                    fallback: Bool = false) throws -> RestartVerification {
            var startup: [String: Any] = ["phase": phase]
            if let listening { startup["listening"] = listening }
            let snapshot = try DisplaySnapshot(data: JSONSerialization.data(withJSONObject: [
                "schema_version": 2, "process": ["pid": pid],
                "startup": startup, "config_revision": revision
            ]))
            var clock = 0.0
            return try RestartVerification.wait(
                previousPID: 98, config: ["STATS_ENDPOINT": "1"], revision: "latest",
                pid: { 99 }, snapshot: { snapshot },
                listening: { _, port in
                    check(listening == nil)
                    checkEqual(port, 3390)
                    return fallback
                }, now: { clock }, pause: { clock += $0 })
        }
        checkEqual(try verify("ready", true), .ready)
        checkEqual(try verify("permission_required", true), .permissionRequired)
        checkEqual(try verify("permission_required", nil, fallback: true), .permissionRequired)
        checkThrows(try verify("permission_required", nil))
        checkThrows(try verify("permission_required", false))
        checkThrows(try verify("ready", true, pid: 98))
        checkThrows(try verify("ready", true, revision: "stale"))
        checkThrows(try verify("failed", true))
    }

    func testDisplayWakeTimeoutDraftAndRoundTrip() throws {
        let doc = try ConfigDocument(data: Data("VD_WIDTH=3840\nVD_HEIGHT=2160\nVD_HIDPI=1\nMODIFIER_LAYOUT=swap-left-win-alt\nAUTO_UNLOCK=1\n".utf8))
        let legacy = DisplayWakeTimeout(config: doc.values)
        checkEqual(legacy.selection, "3")
        checkFalse(legacy.suppliedByExtraFlags)
        let saved = try ConfigDocument(data: doc.replacing(["DISPLAY_WAKE_TIMEOUT_SECS": "15"]))
        checkEqual(DisplayWakeTimeout(config: saved.values).selection, "15")
        checkEqual(saved.values.filter { $0.key != "DISPLAY_WAKE_TIMEOUT_SECS" }, doc.values)
        let advanced = DisplayWakeTimeout(config: ["DISPLAY_WAKE_TIMEOUT_SECS": "", "EXTRA_FLAGS": "--display-wake-timeout-secs=08"])
        checkEqual(advanced.selection, "8")
        check(advanced.suppliedByExtraFlags)
        checkEqual(DisplayWakeTimeout(config: ["DISPLAY_WAKE_TIMEOUT_SECS": "bad"]).selection, "bad")
    }
}

private func checkEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) { if lhs != rhs { fatalError("Expected \(rhs), got \(lhs)", file: file, line: line) } }
private func check(_ condition: Bool, file: StaticString = #file, line: UInt = #line) { if !condition { fatalError("Assertion failed", file: file, line: line) } }
private func checkFalse(_ condition: Bool, file: StaticString = #file, line: UInt = #line) { check(!condition, file: file, line: line) }
private func fail(_ message: String) { fatalError(message) }
private func checkThrows<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) { do { _ = try expression() } catch { return }; fatalError("Expected an error", file: file, line: line) }
@main struct ConfigSupportTestRunner {
    static func main() throws {
        let tests = ConfigDocumentTests()
        try tests.testServerCompatibleParsingAndChangedKeyDeduplication()
        try tests.testMixedLinesCommentsAndEscapedFlags()
        try tests.testRejectsMultilineChanges()
        try tests.testRejectedCandidateLeavesLiveFileAndServiceUntouched()
        try tests.testExternalChangeDuringValidationIsNotOverwritten()
        try tests.testActivationFailureRestoresExactOriginalBytes()
        try tests.testSuccessfulTransactionWritesAllKeysAndActivatesOnce()
        try tests.testUneditedH264AckLimitSurvivesConfigurationApply()
        try tests.testRestartCommandAllowsSlowCleanupAndInspectionStillTimesOut()
        try tests.testConfigurationCommandKeepsBoundedTailWithoutPipeDeadlock()
        try tests.testPrivatePermissionsAndRollbackExternalChange()
        try tests.testProtocolVersionsAndUnknownDisplayFields()
        try tests.testConcurrentControllerCannotReplaceCandidate()
        try tests.testExtraFlagsGroupingMatchesServerGrammar()
        try tests.testDisplayWakeTimeoutDraftAndRoundTrip()
        try tests.testDeviceDisplayNames()
        try tests.testMigrationWaitsForBootout()
        try tests.testExistingAgentRestartsWithoutReload()
        tests.testStartupFailsClosedOnLaunchctlErrors()
        try tests.testStartupTimeoutAndFirstInstall()
        try tests.testListenerVerification()
        try tests.testListenerAndPermissionsAreIndependent()
        print("ConfigSupport: 22 tests passed (no server or user configuration touched)")
    }
}
