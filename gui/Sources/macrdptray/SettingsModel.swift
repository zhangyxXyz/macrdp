import AppKit
import SwiftUI
import ConfigSupport

private struct ConfigurationReview: Error { let warnings: [String] }

/// Injectable service boundary. Tests write only to a temporary configuration.
struct SettingsApply {
    let url: URL
    let pid: () throws -> Int?
    let validate: (URL) throws -> ConfigValidation
    let restart: () throws -> RestartVerification
}

// Draft model backing the tabbed Settings window (SettingsWindow.swift).
//
// Everything the old menu toggled lands in config.env as KEY=value, applied by
// re-exec'ing the LaunchAgent (`launchctl kickstart -k`). The menu wrote + kick-
// started on EVERY click (one server restart per toggle). This model instead
// loads config.env into an in-memory `draft`, lets the UI mutate the draft with
// NO disk write and NO restart, and applies everything at once on Apply (write
// the changed keys, then a single kickstart). Revert reloads from disk.
//
// Imperative actions (password, smart-card installer, camera extension, log/pane
// opens) are NOT part of the draft — they run immediately via the controller,
// exactly as before. Only declarative config lives in the draft.
final class SettingsModel: ObservableObject {
    unowned let controller: AppController
    let isSample: Bool

    /// Config exactly as last read from disk (all keys, GUI-managed or not).
    /// The draft compares against this verbatim; legacy-key back-compat (e.g.
    /// CAPTURE_PRIMARY) is handled by computed accessors, not by rewriting it.
    @Published private(set) var saved: [String: String]
    /// Working copy the UI edits; differs from `saved` exactly when dirty.
    @Published var draft: [String: String]
    /// Set after a successful Apply, for transient "Applied ✓" feedback.
    @Published var lastAppliedAt: Date?
    @Published var applyMessage: String?
    @Published var applyError: String?
    @Published var isApplying = false
    @Published private(set) var isRestarting = false
    private var reviewedDraft: [String: String]?
    @Published var capabilities: ServerCapabilities?
    @Published var capabilityError: String?
    @Published var reviewWarnings: [String] = []
    private var savedData: Data?
    /// Cached at open + after Apply (NOT recomputed in the view body — it shells
    /// out to `launchctl`, which per-render would spawn a subprocess per keystroke).
    @Published private(set) var serverRunning = false
    /// Which section the sidebar shows. Hoisted here (not local @State) so the
    /// main-menu "Section" items can navigate the window too.
    @Published var section: SettingsSection = .status

    /// A model over `sample` instead of the on-disk config, for
    /// `--render-screenshots`: reads and writes nothing.
    init(controller: AppController, sample: [String: String]) {
        self.controller = controller
        self.isSample = true
        self.saved = sample
        self.draft = sample
        capabilities = try? ServerCapabilities(data: Data("""
        {"schema_version":1,"features":["config_validation","modifier_layout"],
         "supported_config_keys":["NETWORK_AUTODETECT","MODIFIER_LAYOUT","RESOLUTION_POLICY",
         "LIVE_RESIZE","VD_HIDPI","DISPLAY_WAKE_TIMEOUT_SECS","MAIN_DISPLAY_WHILE_CONNECTED","MULTI_MONITOR",
         "RELAY_SOCKET","CURSOR_SCALE","AUDIO_CAPTURE_SCOPE","AUDIO_OUTPUT_UID"]}
        """.utf8))
    }

    init(controller: AppController) {
        self.controller = controller
        self.isSample = false
        controller.ensureConfigExists()
        let loaded = Result { try ConfigDocument(data: Data(contentsOf: controller.configURL)) }
        let document = try? loaded.get()
        let cfg = document?.values ?? [:]
        self.saved = cfg
        self.draft = cfg
        self.savedData = document?.data
        if case .failure(let error) = loaded { self.applyError = "Could not read configuration: " + error.localizedDescription }
        refreshCapabilities()
    }

    /// Sample screenshots must not query this Mac's installed drivers.
    var smartcardHandlerStatus: AppController.SmartcardHandlerStatus {
        isSample ? .notInstalled : controller.smartcardHandlerStatus()
    }

    var micDriverStatus: AppController.MicDriverStatus {
        isSample ? .notInstalled : controller.micDriverStatus()
    }

    private func refreshCapabilities() {
        capabilities = nil; capabilityError = nil
        let controller = self.controller
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try controller.serverCapabilities() }
            let running = controller.agentState().pid != nil
            DispatchQueue.main.async {
                self?.serverRunning = running
                switch result {
                case .success(let capabilities): self?.capabilities = capabilities
                case .failure(let error): self?.capabilityError = error.localizedDescription
                }
            }
        }
    }

    /// True when the draft diverges from the on-disk config, i.e. Apply has work.
    var isDirty: Bool { draft != saved }
    var canApply: Bool { savedData != nil && capabilities?.canValidate == true && !audioRoute.needsDevice }

    func reload() {
        do {
            let document = try ConfigDocument(data: Data(contentsOf: controller.configURL))
            saved = document.values
            draft = document.values
            savedData = document.data
        } catch {
            savedData = nil
            applyError = "Could not read configuration: " + error.localizedDescription
        }
    }

    func revert() {
        guard !isApplying else { return }
        applyError = nil; applyMessage = nil; reviewWarnings = []; reviewedDraft = nil
        reload(); refreshCapabilities()
    }

    /// Write every changed key, then kickstart once (if the server is running).
    func apply(acceptWarnings: Bool = false) {
        guard !isApplying, !isSample, isDirty else { return }
        guard !audioRoute.needsDevice else {
            applyError = L("Choose an output device in Media before applying changes.")
            return
        }
        guard let expected = savedData, capabilities?.canValidate == true else {
            applyError = "A server with configuration validation is required. Reload the settings after updating the server."
            return
        }
        apply(using: SettingsApply(url: controller.configURL, pid: controller.configurationPID,
                                   validate: controller.validateConfiguration, restart: controller.restartAndVerifyConfiguration),
              expected: expected, acceptWarnings: acceptWarnings)
    }

    func apply(using operation: SettingsApply, expected: Data, acceptWarnings: Bool = false) {
        guard !isApplying, isDirty else { return }
        let snapshot = draft
        let changes = snapshot.filter { saved[$0.key] != $0.value }
        let accepted = acceptWarnings && reviewedDraft == snapshot ? reviewWarnings : []
        reviewWarnings = []; reviewedDraft = nil
        isApplying = true; applyError = nil; applyMessage = nil; lastAppliedAt = nil
        DispatchQueue.global(qos: .utility).async { [self] in
            var restarted: RestartVerification?
            let result = Result {
                let running = try operation.pid() != nil
                let data = try ConfigTransaction.apply(url: operation.url, expected: expected, changes: changes,
                    validate: { candidate in
                        let warnings = try operation.validate(candidate).warnings
                        if !warnings.isEmpty && warnings != accepted {
                            throw ConfigurationReview(warnings: warnings)
                        }
                    }, activate: {
                        guard running else { return }
                        DispatchQueue.main.async { self.isRestarting = true }
                        restarted = try operation.restart()
                    })
                return try ConfigDocument(data: data)
            }
            let running = try? operation.pid() != nil
            let outcome = restarted
            DispatchQueue.main.async {
                if let running { self.serverRunning = running }
                switch result {
                case .success(let document):
                    // Preserve changes made after Apply, including edits to the same key.
                    let edits = self.draft.filter { snapshot[$0.key] != $0.value }
                    self.savedData = document.data
                    self.saved = document.values
                    self.draft = document.values.merging(edits) { _, newer in newer }
                    self.lastAppliedAt = Date()
                    switch outcome {
                    case nil: self.applyMessage = L("Settings saved (server stopped).")
                    case .ready: self.applyMessage = L("Settings saved. Server listening.")
                    case .listeningOnly: self.applyMessage = L("Server listening. Display not verified.")
                    case .permissionRequired: self.applyMessage = L("Server listening. Check Screen Recording and Accessibility permissions.")
                    }
                case .failure(let error):
                    if let review = error as? ConfigurationReview {
                        if snapshot == self.draft {
                            self.reviewedDraft = snapshot
                            self.reviewWarnings = review.warnings
                        }
                    } else { self.applyError = error.localizedDescription }
                }
                self.isRestarting = false
                self.isApplying = false
            }
        }
    }

    // MARK: - Typed value access + SwiftUI bindings

    /// As the server reads it: 1/true/yes/on or 0/false/no/off; absent, empty
    /// or anything else is the default.
    func bool(_ key: String, default def: Bool = false) -> Bool {
        parseConfigBool(draft[key] ?? "") ?? def
    }

    func string(_ key: String, default def: String = "") -> String { draft[key] ?? def }

    func setBool(_ key: String, _ value: Bool) {
        reviewWarnings = []
        // Video migration requires H.264. Clear it before normalize() can
        // turn H.264 back on, leaving the UDP tunnel available for audio.
        if key == "ENABLE_H264", !value, bool("UDP_MIGRATE_EGFX") {
            draft["UDP_MIGRATE_EGFX"] = "0"
        }
        draft[key] = value ? "1" : "0"
        normalize()
    }

    func setString(_ key: String, _ value: String) {
        reviewWarnings = []
        draft[key] = value
        normalize()
    }

    func boolBinding(_ key: String, default def: Bool = false) -> Binding<Bool> {
        Binding(get: { self.bool(key, default: def) }, set: { self.setBool(key, $0) })
    }

    func stringBinding(_ key: String, default def: String = "") -> Binding<String> {
        Binding(get: { self.string(key, default: def) }, set: { self.setString(key, $0) })
    }

    struct AudioRoute {
        let remoteOnly: Bool
        let scope: String
        let uid: String
        let forcedRemote: Bool
        let forcedRoute: Bool
        var needsDevice: Bool {
            remoteOnly && scope == "device" && uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var audioRoute: AudioRoute {
        let flags = try? ExtraFlags(string("EXTRA_FLAGS"))
        let forced = flags?.contains("--audio-remote-only") == true
        return AudioRoute(
            remoteOnly: forced || bool("AUDIO_REMOTE_ONLY"),
            scope: flags?.value("--audio-capture-scope") ?? string("AUDIO_CAPTURE_SCOPE", default: "default"),
            uid: flags?.value("--audio-output-uid") ?? string("AUDIO_OUTPUT_UID"),
            forcedRemote: forced,
            forcedRoute: flags?.contains("--audio-capture-scope") == true || flags?.contains("--audio-output-uid") == true
        )
    }

    // MARK: - Dependent-key constraints (mirror the old menu auto-enable logic)

    // Turning a PARENT off is always authoritative — it resets its dependent
    // child, never the reverse (a child requirement must not re-enable a parent
    // the user just switched off). Enabling a mode forces its parent on in the
    // setter that owns that intent (setPrimaryMode), not here. Each branch mutates
    // only when the value would actually change, so an unrelated toggle never
    // appends spurious keys, and a legacy CAPTURE_PRIMARY=1 config is left intact
    // until the user touches the display settings.
    private func normalize() {
        let mode = draft["PRIMARY_MODE"] ?? ""
        let modeActive = mode != "" && mode != "none"
        // Virtual display off => no primary-screen takeover (reset the mode +
        // retire the legacy capture flag). No "force VD on" branch: setPrimaryMode
        // already enables VD when a mode is chosen, so this can't fight a VD-off.
        if !bool("VIRTUAL_DISPLAY") {
            if modeActive { draft["PRIMARY_MODE"] = "none" }
            if bool("RESTORE_WINDOWS_ON_DISCONNECT") {
                draft["RESTORE_WINDOWS_ON_DISCONNECT"] = "0"
            }
            if bool("CAPTURE_PRIMARY") { draft["CAPTURE_PRIMARY"] = "0" }
        }
        // No headless mode => clear the lock/unlock pair. Both only run inside the
        // headless session watcher, so without a mode the server ignores them
        // (with a startup warning) and a stale ON would silently re-arm the moment
        // a mode is picked again. `primaryMode` honors a legacy CAPTURE_PRIMARY=1.
        // The main-display switch is for plain virtual-display mode: the
        // headless modes do it themselves, and the server refuses both.
        if !bool("VIRTUAL_DISPLAY") || primaryMode != "none" {
            if bool("MAIN_DISPLAY_WHILE_CONNECTED") {
                draft["MAIN_DISPLAY_WHILE_CONNECTED"] = "0"
            }
        }
        if primaryMode == "none" {
            if bool("LOCK_ON_DISCONNECT") { draft["LOCK_ON_DISCONNECT"] = "0" }
            if bool("AUTO_UNLOCK") { draft["AUTO_UNLOCK"] = "0" }
        }
        // Multi-monitor only where the server accepts it: it refuses to start
        // with --multi-monitor and no virtual display, a headless mode, or
        // --no-client-resolution (in EXTRA_FLAGS).
        if bool("MULTI_MONITOR") && !multiMonitorAllowed {
            draft["MULTI_MONITOR"] = "0"
        }
        // Tunnel off => clear the video-migrate child. Tunnel on + migrate on =>
        // ensure H.264 (the migrate toggle is UI-disabled until the tunnel is on,
        // so this never has to re-enable the tunnel itself).
        if !bool("ENABLE_UDP_MULTITRANSPORT") {
            if bool("UDP_MIGRATE_EGFX") { draft["UDP_MIGRATE_EGFX"] = "0" }
        } else if bool("UDP_MIGRATE_EGFX") {
            draft["ENABLE_H264"] = "1"
        }
    }

    // MARK: - Multi-monitor

    /// Whether `MULTI_MONITOR` can be on: the server needs the virtual display
    /// and refuses it with a headless mode or `--no-client-resolution`. (A HiDPI
    /// virtual display is fine: multi-monitor sessions run at 1x.)
    var multiMonitorAllowed: Bool {
        return bool("VIRTUAL_DISPLAY") && primaryMode == "none" && resolutionPolicy == "client"
    }

    // MARK: - Network bind (loopback <-> all interfaces, port preserved)

    var bindDisplay: String {
        if let bind = draft["BIND"] { return bind }
        return (try? ExtraFlags(string("EXTRA_FLAGS")))?.value("--bind") ?? "127.0.0.1:3390"
    }

    /// On for any address other than loopback: `[::]:3390` or a LAN address
    /// accepts connections from the network just as `0.0.0.0` does.
    var allowNetwork: Bool { !Self.isLoopbackBind(bindDisplay) }

    static func isLoopbackBind(_ bind: String) -> Bool {
        var host = bind.trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            host = String(host[host.index(after: host.startIndex)..<end])
        } else if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host.hasPrefix("127.") || host == "::1" || host.lowercased() == "localhost"
    }

    func setAllowNetwork(_ on: Bool) {
        let port = bindDisplay.split(separator: ":").last.map(String.init) ?? "3390"
        // A hand-edited --bind is effective only without a dedicated key.
        // Migrate it to BIND on user action to avoid conflicting listeners.
        let extra = string("EXTRA_FLAGS")
        let cleaned = Self.stripFlag(extra, flag: "--bind")
        if cleaned != extra { draft["EXTRA_FLAGS"] = cleaned }
        setString("BIND", "\(on ? "0.0.0.0" : "127.0.0.1"):\(port)")
    }

    // MARK: - Primary-screen mode

    /// Effective mode, honoring a legacy `CAPTURE_PRIMARY=1` config that predates
    /// `PRIMARY_MODE` (so the picker reflects reality without rewriting the file).
    var primaryMode: String {
        // The server's rule (src/main.rs): case and spaces ignored, an unknown
        // mode is none, and the old CAPTURE_PRIMARY applies when the mode is
        // none, empty or absent.
        let m = (draft["PRIMARY_MODE"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if ["detach", "capture", "shield"].contains(m) { return m }
        if !m.isEmpty && m != "none" { return "none" }
        return bool("CAPTURE_PRIMARY") ? "capture" : "none"
    }

    /// Choosing a mode makes `PRIMARY_MODE` authoritative and retires the legacy
    /// `CAPTURE_PRIMARY` boolean, so the server never sees a conflicting pair.
    func setPrimaryMode(_ mode: String) {
        reviewWarnings = []
        draft["PRIMARY_MODE"] = mode
        if mode != "none" { draft["VIRTUAL_DISPLAY"] = "1" }
        if bool("CAPTURE_PRIMARY") { draft["CAPTURE_PRIMARY"] = "0" }
        normalize()
    }

    // MARK: - Virtual-display resolution

    var supportsModifierLayout: Bool { capabilities?.features.contains("modifier_layout") == true && capabilities?.keys.contains("MODIFIER_LAYOUT") == true }
    var modifierLayout: String {
        if let explicit = draft["MODIFIER_LAYOUT"] { return explicit }
        return (try? ExtraFlags(string("EXTRA_FLAGS")))?.value("--modifier-layout") ?? "standard"
    }
    var modifierLayoutBinding: Binding<String> {
        Binding(get: { self.modifierLayout }, set: { self.setString("MODIFIER_LAYOUT", $0) })
    }
    var hasKeyboardOverrides: Bool {
        guard let flags = try? ExtraFlags(string("EXTRA_FLAGS")) else { return false }
        return flags.contains("--modifier-layout") || flags.contains("--map-ctrl-to-cmd")
    }
    var optionKeyHint: String { modifierLayout == "standard" ? "Alt" : (modifierLayout == "swap-left-win-alt" ? L("left Windows or right Alt") : "Windows") }

    var supportsDisplayPolicy: Bool { capabilities?.canConfigureDisplay == true }
    var displayWakeTimeout: DisplayWakeTimeout { DisplayWakeTimeout(config: draft) }
    var resolutionPolicy: String {
        if let explicit = draft["RESOLUTION_POLICY"] { return explicit }
        guard let flags = try? ExtraFlags(string("EXTRA_FLAGS")) else { return "unknown" }
        if let policy = flags.value("--resolution-policy") { return policy }
        return flags.contains("--no-client-resolution") ? "fixed" : "client"
    }
    var virtualScale: String {
        if let explicit = draft["VD_HIDPI"] { return explicit }
        guard let flags = try? ExtraFlags(string("EXTRA_FLAGS")) else { return "unknown" }
        if flags.contains("--virtual-display-hidpi") {
            return flags.value("--virtual-display-hidpi") ?? "1"
        }
        return "0"
    }
    var displayOverrides: String? {
        guard let flags = try? ExtraFlags(string("EXTRA_FLAGS")) else { return L("Correct the extra flags in Advanced to verify display settings.") }
        let names = ["--no-client-resolution", "--width", "--height", "--virtual-display", "--virtual-display-hidpi", "--hidpi", "--live-resize", "--resolution-policy", "--max-client-size", "--capture-primary", "--detach-primary", "--shield-primary"]
        let conflicts = names.filter { flags.contains($0) }
        return conflicts.isEmpty ? nil : L("Check these display overrides in Advanced → Extra flags before applying changes. They will be preserved. %@", conflicts.joined(separator: ", "))
    }
    var resolutionOptions: [(String, String)] {
        var options = AppController.resolutions.map { ("\($0.0)x\($0.1)", $0.2) }
        if !options.contains(where: { $0.0 == resolution }) {
            options.append((resolution, resolution.replacingOccurrences(of: "x", with: " × ") + " " + L("(current custom size)")))
        }
        return options
    }

    var resolution: String {
        "\(string("VD_WIDTH", default: "1920"))x\(string("VD_HEIGHT", default: "1080"))"
    }
    func setResolution(_ wxh: String) {
        reviewWarnings = []
        let parts = wxh.split(separator: "x")
        guard parts.count == 2 else { return }
        draft["VD_WIDTH"] = String(parts[0])
        draft["VD_HEIGHT"] = String(parts[1])
        normalize()
    }

    // MARK: - H.264 bitrate ceiling (Mbit/s)

    /// Effective ceiling: the BITRATE key if set, else a `--bitrate N` left in
    /// EXTRA_FLAGS (back-compat with hand-edited configs), else the default (6).
    var bitrateMbps: String {
        if let b = draft["BITRATE"], !b.isEmpty { return b }
        if let n = (try? ExtraFlags(string("EXTRA_FLAGS")))?.value("--bitrate") { return n }
        return "6"
    }

    /// Set the ceiling via BITRATE and strip any `--bitrate N` from EXTRA_FLAGS so
    /// the two can never disagree (the server would otherwise take the last one).
    func setBitrate(_ mbps: String) {
        reviewWarnings = []
        draft["BITRATE"] = mbps
        let extra = string("EXTRA_FLAGS")
        let cleaned = Self.stripFlag(extra, flag: "--bitrate")
        if cleaned != extra { draft["EXTRA_FLAGS"] = cleaned }
        normalize()
    }

    // MARK: - Cursor pointer scale (CURSOR_SCALE)

    /// Presets shown in the cursor-scale Picker.
    static var cursorScalePresets: [(String, String)] {
        [
            ("1.0", L("1.0× (native size)")),
            ("1.25", "1.25×"),
            ("1.5", "1.5×"),
            ("1.75", "1.75×"),
            ("2.0", "2.0×"),
            ("2.5", "2.5×"),
            ("3.0", "3.0×"),
        ]
    }

    /// Effective cursor scale: CURSOR_SCALE if set, else `--cursor-scale N` in
    /// EXTRA_FLAGS, else "1.0". Normalizes whole numbers like "1"/"2" to "1.0"/"2.0".
    var cursorScale: String {
        let raw: String
        if let s = draft["CURSOR_SCALE"]?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            raw = s
        } else if let s = (try? ExtraFlags(string("EXTRA_FLAGS")))?.value("--cursor-scale") {
            raw = s
        } else {
            return "1.0"
        }
        if let d = Double(raw) {
            for (tag, _) in Self.cursorScalePresets {
                if let td = Double(tag), abs(d - td) < 0.001 { return tag }
            }
        }
        return raw
    }

    func setCursorScale(_ value: String) {
        reviewWarnings = []
        draft["CURSOR_SCALE"] = value
        let extra = string("EXTRA_FLAGS")
        let cleaned = Self.stripFlag(extra, flag: "--cursor-scale")
        if cleaned != extra { draft["EXTRA_FLAGS"] = cleaned }
        normalize()
    }

    private static func stripFlag(_ extra: String, flag: String) -> String {
        guard let flags = try? ExtraFlags(extra), flags.contains(flag) else { return extra }
        return flags.removing(flag)
    }

    // MARK: - Ctrl->Cmd exclude list (NO_REMAP_APPS)

    func excludeList() -> [String] {
        string("NO_REMAP_APPS")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func setExcludeList(_ apps: [String]) {
        var seen = Set<String>()
        let deduped = apps.filter { !$0.isEmpty && seen.insert($0).inserted }
        setString("NO_REMAP_APPS", deduped.joined(separator: ","))
    }

    func isExcluded(_ bundle: String) -> Bool { excludeList().contains(bundle) }

    func toggleExclude(_ bundle: String, _ on: Bool) {
        var list = excludeList()
        if on {
            if !list.contains(bundle) { list.append(bundle) }
        } else {
            list.removeAll { $0 == bundle }
        }
        setExcludeList(list)
    }

    /// Pick any .app and add its bundle id to the exclude list (draft-only; the
    /// change applies with the next Apply). Reads the id off the bundle so the
    /// user never types it.
    func addExcludeApp() {
        let panel = NSOpenPanel()
        panel.title = L("Choose an App to Keep Ctrl Unmapped In")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url)?.bundleIdentifier else { return }
        // The id is the app's own claim; refuse one that isn't a plain bundle
        // id rather than write it into config.env (see ConfigSafety.swift).
        guard isValidBundleIdentifier(bundle) else {
            NSSound.beep()
            return
        }
        var list = excludeList()
        list.append(bundle)
        setExcludeList(list)
    }

    // MARK: - Remote-desktop preset (draft-only)

    /// Stage the recommended "remote into my Mac" config in the draft (headless
    /// virtual display + detach the physical panel + H.264 + app-switcher HUD).
    /// The user reviews and hits Apply; unlike the old menu preset it does not
    /// self-install/start — Start on the tray does that.
    func applyRemoteDesktopPreset() {
        reviewWarnings = []
        draft["VIRTUAL_DISPLAY"] = "1"
        draft["PRIMARY_MODE"] = "detach"
        draft["ENABLE_H264"] = "1"
        draft["APP_SWITCHER_HUD"] = "1"
        if (draft["VD_WIDTH"] ?? "").isEmpty { draft["VD_WIDTH"] = "1920" }
        if (draft["VD_HEIGHT"] ?? "").isEmpty { draft["VD_HEIGHT"] = "1080" }
        normalize()
    }
}
