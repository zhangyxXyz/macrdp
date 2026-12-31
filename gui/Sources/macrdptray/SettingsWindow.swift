import AppKit
import SwiftUI
import Combine
import ConfigSupport

// The tabbed Settings window opened by "Show macrdp…". A SwiftUI TabView hosted
// in a plain NSWindow (the status-bar item stays AppKit). While the window is
// open the app switches to a .regular activation policy so it behaves like a
// real app (Dock icon + reliable focus + a working Edit menu for the text
// fields); it drops back to .accessory (menu-bar-only) when the window closes.

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let model: SettingsModel
    private let onClose: () -> Void

    init(controller: AppController, onClose: @escaping () -> Void) {
        self.model = SettingsModel(controller: controller)
        self.onClose = onClose
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 580),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = L("macrdp Settings")
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    func show() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !model.isApplying else { return false }
        guard model.isDirty else { return true }
        let a = NSAlert()
        a.messageText = L("Discard unsaved changes?")
        a.informativeText = L("Some settings haven't been applied yet. Close and discard them?")
        a.addButton(withTitle: L("Discard"))
        a.addButton(withTitle: L("Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if model.controller.setupWindowController == nil && model.controller.aboutWindowController == nil {
            NSApp.setActivationPolicy(.accessory)
        }
        let app = model.controller
        onClose()
        if !app.showsPermissions { app.setupModel.dismissed() }
    }
}

// MARK: - Controller wiring

extension AppController {
    /// Open (or bring forward) the Settings window.
    @objc func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(controller: self) { [weak self] in
                self?.settingsWindowController = nil
            }
        }
        settingsWindowController?.show()
    }

    /// Open the Settings window (if needed) and navigate it to a section — the
    /// action behind the main-menu L("Section") items.
    @objc func selectSection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let s = SettingsSection(rawValue: raw) else { return }
        showSettings()
        settingsWindowController?.model.section = s
    }

    /// A minimal main menu so the standard editing shortcuts (Cmd+C/V/X/Z/A) work
    /// in the window's text fields and Cmd+W/Cmd+Q behave. Set once at launch; it
    /// only shows while the app is .regular (the Settings window open).
    func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("About macrdp"), action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: SetupText.guide, action: #selector(showSetupGuide), keyEquivalent: "").target = self
        appMenu.addItem(languageMenuItem())
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Hide macrdp"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit macrdp Controller"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: L("Edit"))
        editMenu.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        // Section menu — the same categories as the sidebar, navigable from the
        // menu bar (⌘1…⌘5). Each item drives SettingsModel.section.
        let sectionItem = NSMenuItem()
        main.addItem(sectionItem)
        let sectionMenu = NSMenu(title: L("Section"))
        for (i, s) in SettingsSection.allCases.enumerated() {
            let mi = NSMenuItem(
                title: s.title, action: #selector(selectSection(_:)),
                keyEquivalent: i < 9 ? String(i + 1) : "")
            mi.target = self
            mi.representedObject = s.rawValue
            sectionMenu.addItem(mi)
        }
        sectionItem.submenu = sectionMenu

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: L("Window"))
        windowMenu.addItem(withTitle: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu

        NSApp.mainMenu = main
    }
}

// MARK: - Sections

/// The settings categories — shown all-at-once in the sidebar AND as a L("Section")
/// menu in the main menu bar (each drives `SettingsModel.section`).
enum SettingsSection: String, CaseIterable, Identifiable {
    case status, connection, display, media, advanced
    var id: String { rawValue }
    var title: String {
        switch self {
        case .status: return L("Status")
        case .connection: return L("Connection")
        case .display: return L("Display")
        case .media: return L("Media")
        case .advanced: return L("Advanced")
        }
    }
    var icon: String {
        switch self {
        case .status: return "gauge.medium"
        case .connection: return "network"
        case .display: return "display"
        case .media: return "play.rectangle"
        case .advanced: return "gearshape.2"
        }
    }
}

// MARK: - Root view

struct SettingsView: View {
    @ObservedObject var language = AppLanguage.shared
    @ObservedObject var model: SettingsModel
    /// Window content height; `--render-screenshots` raises it so a long
    /// section is drawn in full.
    var height: CGFloat = 640

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // All categories visible at once (System-Settings-style sidebar).
                VStack(spacing: 0) {
                    List(SettingsSection.allCases, selection: Binding(
                        get: { model.section },
                        set: { if let s = $0 { model.section = s } })) { section in
                        Label(section.title, systemImage: section.icon).tag(section)
                    }
                    .listStyle(.sidebar)
                    Divider()
                    LanguagePicker()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .frame(width: 176)

                Divider()

                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            if let error = model.applyError ?? model.capabilityError {
                ScrollView {
                    Text(error).font(.caption).foregroundColor(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 95).padding(.horizontal, 12).padding(.top, 8)
            }
            if !model.reviewWarnings.isEmpty {
                ScrollView {
                    Text(L("Review before saving") + "\n" + model.reviewWarnings.joined(separator: "\n"))
                        .font(.caption).foregroundColor(.orange).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 85).padding(.horizontal, 12)
            }

            HStack {
                status
                Spacer()
                Button(L("Reload")) { model.revert() }
                    .disabled(model.isApplying)
                Button(model.reviewWarnings.isEmpty ? (model.serverRunning ? L("Apply & restart") : L("Save")) : L("Apply with warnings")) {
                    model.apply(acceptWarnings: !model.reviewWarnings.isEmpty)
                }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.isDirty || model.isApplying || !model.canApply)
            }
            .padding(12)
        }
        .frame(width: 740, height: height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, Locale(identifier: language.effective.rawValue))
        // Re-evaluate localized child views while keeping the same draft and section.
        .id(language.choice)
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .status: StatusView(model: model)
        case .connection: ConnectionTab(model: model)
        case .display: DisplayTab(model: model)
        case .media:
            // Video, audio and every redirection, in one scrolling form.
            Form {
                VideoTab(model: model)
                AudioTab(model: model)
                RedirectionTab(model: model)
            }
            .formStyle(.grouped)
        case .advanced:
            Form {
                InputTab(model: model)
                AdvancedTab(model: model)
                PermissionsTab(model: model).disabled(model.isApplying)
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder private var status: some View {
        if model.isApplying {
            ProgressView().controlSize(.small)
            Text(model.isRestarting ? L("Saved — restarting server…") : L("Validating and applying…")).font(.callout)
        } else if model.audioRoute.needsDevice {
            Text(L("Choose an output device in Media before applying changes."))
                .font(.caption).foregroundColor(.orange)
        } else if let message = model.applyMessage, !model.isDirty {
            Text(message).font(.caption).foregroundColor(.secondary)
        } else if model.isDirty {
            Label(model.serverRunning ? L("Applying changes disconnects remote sessions") : L("Unsaved changes"),
                  systemImage: "pencil.circle")
                .font(.callout).foregroundColor(.secondary)
        } else {
            Text(model.serverRunning ? L("Server running") : L("Server stopped"))
                .font(.callout).foregroundColor(.secondary)
        }
    }
}

// MARK: - Tabs

private struct ConnectionTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            Section(L("Network")) {
                Toggle(L("Allow connections from the network"), isOn: Binding(
                    get: { model.allowNetwork },
                    set: { on in
                        if on {
                            let a = NSAlert()
                            a.messageText = L("Allow connections from the network?")
                            a.informativeText = L("macrdp will listen on all interfaces (0.0.0.0), so other devices on your network can connect. Access still requires TLS and your macOS account password — enable only on a network you trust.")
                            a.addButton(withTitle: L("Allow"))
                            a.addButton(withTitle: L("Cancel"))
                            NSApp.activate(ignoringOtherApps: true)
                            guard a.runModal() == .alertFirstButtonReturn else { return }
                        }
                        model.setAllowNetwork(on)
                    }))
                HStack {
                    Text(L("Listening on"))
                    Spacer()
                    Text(model.bindDisplay).foregroundColor(.secondary)
                }
                Text(L("Off = loopback only (127.0.0.1), reachable from this Mac only."))
                    .font(.caption).foregroundColor(.secondary)
            }
            if model.capabilities?.keys.contains("NETWORK_AUTODETECT") == true {
                Section(L("Connection quality")) {
                    let flags = try? ExtraFlags(model.string("EXTRA_FLAGS"))
                    let forcedOff = flags?.contains("--no-network-autodetect") == true
                    let overridden = forcedOff || flags?.contains("--network-autodetect") == true
                    Toggle(L("Report connection quality to the client"),
                           isOn: overridden ? .constant(!forcedOff) : model.boolBinding("NETWORK_AUTODETECT", default: true))
                        .disabled(overridden)
                    Text(overridden
                        ? L("Remove the network auto-detection option from Advanced → Extra flags to edit this setting here.")
                        : L("Measures round-trip time with small probes and bandwidth from large pictures, and reports them to clients that show connection quality, such as mstsc and Windows App. Without it they can warn “Your network might be slow” on a fast network."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section(L("Account")) {
                switch configPasswordSource(model.draft, user: NSUserName()) {
                case .keychain:
                    Button(!model.isSample && model.controller.hasKeychainPassword()
                        ? L("Change Account Password…") : L("Set Account Password…")) {
                        model.controller.setPassword()
                    }.disabled(model.isApplying)
                    Text(L("Your password is stored in the login Keychain. RDP clients sign in with your Mac account."))
                        .font(.caption).foregroundColor(.secondary)
                case .file(let path):
                    Text(L("The server reads the password from %@ (PASSWORD_FILE). RDP clients sign in with your Mac account.", path))
                        .font(.caption).foregroundColor(.secondary)
                case .conflict:
                    Text(L("PASSWORD_FILE and USE_KEYCHAIN=1 are both set, so the server won't start. Set USE_KEYCHAIN=0 in config.env to use the file."))
                        .font(.caption).foregroundColor(.secondary)
                case .other:
                    Text(L("The server doesn't read the password from the Keychain (USE_KEYCHAIN=0)."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section(L("Quick setup")) {
                Button(L("Set Up Remote Desktop Preset")) { model.applyRemoteDesktopPreset() }
                Text(L("Enable a headless virtual display, detach the physical screen and turn on H.264 and the app switcher. Review Display and Media, then click Apply."))
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct VideoTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Group {
            if let overrides = model.displayOverrides {
                Text(overrides).font(.caption).foregroundColor(.orange)
            }
            Section {
                Toggle(L("H.264 video (EGFX / AVC420)"), isOn: model.boolBinding("ENABLE_H264", default: true))
                Text(L("Streams the screen as H.264 — far less bandwidth than legacy bitmaps. Recommended. Clients without an H.264 decoder fall back automatically."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section(L("Bitrate")) {
                Stepper(value: Binding(
                    get: { Int(model.bitrateMbps) ?? 6 },
                    set: { model.setBitrate(String($0)) }), in: 1...50) {
                    Text(L("Ceiling %@ Mbps", model.bitrateMbps))
                }
                .disabled(!model.bool("ENABLE_H264", default: true))
                Toggle(L("Adaptive bitrate (lower under congestion)"), isOn: model.boolBinding("ADAPTIVE_BITRATE"))
                    .disabled(!model.bool("ENABLE_H264", default: true))
                Text(L("The ceiling is the maximum. With Adaptive on, the server drops below it under congestion (thin/lossy link) and climbs back when it clears; on a clean link it stays at the ceiling. H.264 only."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section {
                Toggle(L("Sharp text"), isOn: model.boolBinding("LOSSLESS_TEXT", default: true))
                    .disabled(!model.bool("ENABLE_H264", default: true))
                Text(L("When the screen is still, text and interface details are sent again without compression, so they look crisp rather than slightly blurred. H.264 only; one-monitor sessions."))
                    .font(.caption).foregroundColor(.secondary)
            }
            if !model.bool("VIRTUAL_DISPLAY") { Section {
                Toggle(L("HiDPI capture (Retina pixels)"), isOn: model.boolBinding("HIDPI"))
                Text(L("Captures the primary display at backing (Retina) resolution — crisper, ~4× the pixels. Best with H.264 and a fast client; mstsc can feel laggy at HiDPI."))
                    .font(.caption).foregroundColor(.secondary)
            } } else {
                Section { Text(L("Adjust virtual display scaling in Display."))
                    .font(.caption).foregroundColor(.secondary) }
            }
        }
    }
}

private struct AudioTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        let route = model.audioRoute
        // Sections only: the Media or Advanced pane supplies the Form.
        Group {
            Section {
                Toggle(isOn: route.forcedRemote ? .constant(true) : model.boolBinding("AUDIO_REMOTE_ONLY")) {
                    Text(L("Remote-only playback (experimental)"))
                    Text(L("Mutes the selected output while forwarding audio. Minimizing the RDP window may pause playback. Requires macOS 14.2 or later and permission to record system audio."))
                }
                .disabled(route.forcedRemote)
                if route.remoteOnly {
                    if model.capabilities?.keys.isSuperset(of: ["AUDIO_CAPTURE_SCOPE", "AUDIO_OUTPUT_UID"]) == true {
                        AudioCaptureSettings(model: model, route: route)
                            .disabled(route.forcedRoute)
                    } else if model.capabilities != nil {
                        Text(L("This server mutes all outputs. Update the server to select an output device."))
                            .font(.caption).foregroundColor(.orange)
                    }
                    if route.forcedRemote || route.forcedRoute {
                        Text(L("Remove the audio routing options from Advanced → Extra flags to edit them here."))
                            .font(.caption).foregroundColor(.orange)
                    }
                }
                Toggle(L("AAC audio"), isOn: model.boolBinding("ENABLE_AAC"))
                Text(L("Compresses forwarded audio as AAC-LC (~11× less bandwidth than PCM). Clients without AAC fall back to PCM. Adds ~40–50 ms latency, so it's off by default."))
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

private struct AudioCaptureSettings: View {
    @ObservedObject var model: SettingsModel
    let route: SettingsModel.AudioRoute
    @State private var outputs: AudioOutputs?

    var body: some View {
        Picker(L("Capture and mute"), selection: Binding(
            get: { route.scope }, set: { model.setString("AUDIO_CAPTURE_SCOPE", $0) })) {
            Text(L("Follow system output (recommended)")).tag("default")
            Text(L("All output devices")).tag("all")
            Text(L("Specific output device")).tag("device")
        }
        .task(id: route.scope) {
            // Check only while this pane is visible. This also catches changes
            // to a device's name or availability without a default-route change.
            guard !model.isSample, route.scope != "all" else { return }
            while !Task.isCancelled {
                let snapshot = await AudioOutputs.read()
                guard !Task.isCancelled else { return }
                if outputs != snapshot { outputs = snapshot }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        if route.scope == "all" {
            Text(L("This includes virtual audio devices and may interrupt audio routed between apps."))
                .font(.caption).foregroundColor(.orange)
        } else {
            if route.scope == "device" {
                Picker(L("Output device"), selection: Binding(
                    get: { route.uid }, set: { model.setString("AUDIO_OUTPUT_UID", $0) })) {
                    if route.needsDevice {
                        Text(L("Choose a device…")).tag("")
                    } else if outputs?.label(for: route.uid) == nil {
                        Text(L("Saved device unavailable")).tag(route.uid)
                    }
                    ForEach(outputs?.devices ?? []) { device in
                        Text(verbatim: outputs?.label(for: device.uid) ?? device.name).tag(device.uid)
                    }
                }
                .disabled(outputs?.devices.isEmpty != false)
                .lineLimit(1).truncationMode(.middle)
                if let outputs, route.needsDevice && outputs.devices.isEmpty {
                    Text(L("No compatible output device is available."))
                        .font(.caption).foregroundColor(.orange)
                } else if let outputs, !route.needsDevice && outputs.label(for: route.uid) == nil {
                    Text(L("Forwarding and muting will resume when the saved output is available and supported."))
                        .font(.caption).foregroundColor(.orange)
                }
            } else if let outputs {
                if let name = outputs.defaultLabel {
                    LabeledContent(L("Current output"), value: name)
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text(L("The default output is unavailable or unsupported. Audio will not be forwarded or muted."))
                        .font(.caption).foregroundColor(.orange)
                }
            }
            Text(L("Apps using other outputs may still play sound on this Mac."))
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

private struct DisplayTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            Section(L("Virtual display")) {
                // Each caption is the toggle's second line: a grouped form
                // renders it as a wrapping subtitle. As a separate Text row it
                // was cut to one line here, because the Resolution menu makes
                // the form lay this section's rows out on a single line.
                Toggle(isOn: model.boolBinding("VIRTUAL_DISPLAY")) {
                    Text(L("Headless virtual display"))
                    Text(L("Creates a display for authenticated remote sessions and removes it after restoring the physical displays on disconnect."))
                }
                if let overrides = model.displayOverrides {
                    Text(overrides).font(.caption).foregroundColor(.orange)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                if !model.supportsDisplayPolicy {
                    Text(L("This server has not advertised support for display policies. Update the server to edit these settings."))
                        .font(.caption).foregroundColor(.orange)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Group {
                    Picker(L("Resolution policy"), selection: Binding(get: { model.resolutionPolicy }, set: { model.setString("RESOLUTION_POLICY", $0) })) {
                        Text(L("Follow remote client's request")).tag("client")
                        Text(L("Fixed pixel size")).tag("fixed")
                        if !["client", "fixed"].contains(model.resolutionPolicy) { Text(L("Unknown / invalid")).tag(model.resolutionPolicy) }
                    }
                    Picker(model.resolutionPolicy == "fixed" ? L("Pixel size") : L("Initial / fallback pixel size"), selection: Binding(
                        get: { model.resolution }, set: { model.setResolution($0) })) {
                        ForEach(model.resolutionOptions, id: \.0) { value, label in Text(label).tag(value) }
                    }
                    HStack {
                        TextField(L("Width"), text: model.stringBinding("VD_WIDTH", default: "1920"))
                        Text("×")
                        TextField(L("Height"), text: model.stringBinding("VD_HEIGHT", default: "1080"))
                    }
                    Toggle(L("Allow resolution changes during a session"), isOn: Binding(
                        get: { model.resolutionPolicy == "client" && model.bool("LIVE_RESIZE", default: true) },
                        set: { model.setBool("LIVE_RESIZE", $0) }))
                        .disabled(model.resolutionPolicy == "fixed")
                    Picker(L("Mac interface scaling"), selection: Binding(get: { model.virtualScale }, set: { model.setString("VD_HIDPI", $0) })) {
                        Text(L("100% — standard pixels")).tag("0")
                        Text(L("200% — HiDPI")).tag("1")
                        Text(L("Follow client scale — experimental")).tag("auto")
                        if !["0", "1", "auto"].contains(model.virtualScale) { Text(L("Unknown / invalid")).tag(model.virtualScale) }
                    }
                    Text(model.resolutionPolicy == "client"
                         ? L("Uses the size requested by the client. Live changes require client support.")
                         : L("Keeps this Mac display size when clients connect or resize. The client may fit the image to its window."))
                        .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    Text(L("At 200%, a 4K display has a 1920 × 1080 point workspace. Auto selects a scale supported by macOS."))
                        .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }.disabled(!model.bool("VIRTUAL_DISPLAY") || !model.supportsDisplayPolicy)
                Toggle(isOn: model.boolBinding("RESTORE_WINDOWS_ON_DISCONNECT")) {
                    Text(L("Move windows to the remote session while connected"))
                    Text(L("On connect, the Mac's windows move onto the virtual display the client sees (no Ctrl+Alt+G needed); on disconnect, they move back to the Mac's screen."))
                }
                .disabled(!model.bool("VIRTUAL_DISPLAY"))
                if model.capabilities?.keys.contains("MAIN_DISPLAY_WHILE_CONNECTED") == true {
                    Toggle(isOn: model.boolBinding("MAIN_DISPLAY_WHILE_CONNECTED")) {
                        Text(L("Make the remote display the main one while connected"))
                        Text(L("The Dock, the menu bar and new windows appear in the remote session; the Mac's own screen stays on as a second display, and is main again, with the windows back on it, when the last client leaves."))
                    }
                    .disabled(!model.bool("VIRTUAL_DISPLAY") || model.primaryMode != "none")
                }
                if model.capabilities?.keys.contains("MULTI_MONITOR") == true {
                    Toggle(isOn: model.boolBinding("MULTI_MONITOR")) {
                        Text(L("Use all of the client's monitors (experimental)"))
                        Text(model.multiMonitorAllowed
                            ? L("A client using several monitors (mstsc “Use all my monitors”, Windows App’s multiple displays) gets one remote monitor per local one, each its own virtual display. Multi-monitor sessions run at 1x; with a HiDPI virtual display, one-monitor Retina clients still get a 2x desktop.")
                            : L("Select the virtual display, client-controlled resolution and “Keep local screen on”."))
                    }
                    .disabled(!model.multiMonitorAllowed)
                }
            }
            Section(L("Primary screen (while connected)")) {
                Picker(L("Physical panel"), selection: Binding(
                    get: { model.primaryMode }, set: { model.setPrimaryMode($0) })) {
                    Text(L("Keep local screen on")).tag("none")
                    Text(L("Detach — move apps to remote")).tag("detach")
                    Text(L("Blank — keep apps on Mac (lockable)")).tag("shield")
                    Text(L("Blank — keep apps on Mac (can't lock)")).tag("capture")
                }
                .pickerStyle(.radioGroup)
                Text(L("Detach/Blank auto-enable the virtual display. “Blank (can't lock)” uses capture — while engaged the Mac CANNOT be locked. “Blank (lockable)” shields with a black window and stays lockable."))
                    .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            Section(L("Lock while away (experimental)")) {
                let headless = model.primaryMode != "none"
                Toggle(L("Lock the Mac when the last client disconnects"),
                       isOn: model.boolBinding("LOCK_ON_DISCONNECT"))
                    .disabled(!headless)
                Toggle(L("Unlock it automatically when a client reconnects"),
                       isOn: model.boolBinding("AUTO_UNLOCK"))
                    .disabled(!headless)
                if model.capabilities?.keys.contains("DISPLAY_WAKE_TIMEOUT_SECS") == true {
                    let seconds = 1...15
                    let timeout = model.displayWakeTimeout
                    Picker(L("Display wake timeout"), selection: Binding(
                        get: { model.displayWakeTimeout.selection },
                        set: { model.setString("DISPLAY_WAKE_TIMEOUT_SECS", $0) })) {
                        ForEach(seconds, id: \.self) { time in
                            Text(time == 3 ? L("3 s (default)") : L("%@ s", String(time))).tag(String(time))
                        }
                        if !seconds.contains(Int(timeout.selection) ?? 0) {
                            Text(L("Invalid setting")).tag(timeout.selection)
                        }
                    }
                    .disabled(!headless || !model.bool("AUTO_UNLOCK") || timeout.suppliedByExtraFlags)
                    if timeout.suppliedByExtraFlags {
                        Text(L("Remove --display-wake-timeout-secs from Advanced → Extra flags to edit the timeout here."))
                            .font(.caption).foregroundColor(.secondary)
                    } else {
                        Text(L("Maximum wait for a sleeping display to wake after a client authenticates. Auto-unlock continues as soon as the display is ready."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                } else if headless && model.bool("AUTO_UNLOCK") && model.capabilities != nil {
                    Text(L("Update the server to configure the display wake timeout."))
                        .font(.caption).foregroundColor(.secondary)
                }
                if !headless {
                    Text(L("Needs one of the Detach/Blank modes above."))
                        .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                } else if model.bool("LOCK_ON_DISCONNECT") && !model.bool("AUTO_UNLOCK") {
                    Text(L("Without automatic unlock you'll need to be at the Mac to unlock it — a remote-only Mac would be unreachable once it locks."))
                        .font(.caption).foregroundColor(.orange)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                Text(L("After a short reconnect delay, Detach mode confirms the lock before restoring the displays. Automatic unlock uses your password. Anyone at the Mac can access the unlocked desktop."))
                    .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

private struct InputTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        // Sections only: the Media or Advanced pane supplies the Form.
        Group {
            Section(L("Keyboard")) {
                Picker(L("Layout"), selection: model.stringBinding("KEYBOARD_LAYOUT", default: "")) {
                    ForEach(AppController.keyboardLayouts, id: \.0) { spec, label in
                        Text(label).tag(spec)
                    }
                }
                Text(L("The client layout is detected automatically. You can override it without changing the Mac’s input source."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section(L("Modifier key positions")) {
                Picker(L("Modifier layout"), selection: model.modifierLayoutBinding) {
                    Text(L("Standard (Windows → Command, Alt → Option)")).tag("standard")
                    Text(L("Swap left Windows / Alt")).tag("swap-left-win-alt")
                    Text(L("Swap both Windows / Alt (advanced)")).tag("swap-win-alt")
                }
                .disabled(!model.supportsModifierLayout)
                Text(model.modifierLayout == "standard"
                     ? L("Ctrl → Control, Windows → Command, Alt → Option.")
                     : L("Left Ctrl → Control, left Windows → Option, left Alt → Command.")
                       + " " + (model.modifierLayout == "swap-left-win-alt" ? L("The right modifier keys stay unchanged.") : L("Swapping the right keys can affect AltGr.")))
                    .font(.caption).foregroundColor(.secondary)
                if !model.supportsModifierLayout {
                    Text(L("Update the server to a build supporting modifier layouts to change this setting."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Text(L("Ctrl+Alt+G and Ctrl+Alt+Shift+R always use the same physical keys."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section(L("Windows editing compatibility")) {
                if model.hasKeyboardOverrides {
                    Text(L("Remove conflicting keyboard options from Extra flags before applying these settings."))
                        .font(.caption).foregroundColor(.orange)
                }
                Toggle(L("Use Ctrl+C/V and other Windows editing shortcuts"), isOn: model.boolBinding("MAP_CTRL_TO_CMD"))
                Text(L("Independent of modifier positions. Converts selected editing shortcuts and Ctrl+click to Command; terminals and excluded apps retain Control."))
                    .font(.caption).foregroundColor(.secondary)
                if model.bool("MAP_CTRL_TO_CMD") {
                    ExcludeAppsView(model: model)
                }
            }
            Section(L("Mouse")) {
                Toggle(L("Reverse scroll direction"), isOn: model.boolBinding("REVERSE_SCROLL"))
                Text(L("For a Mac with natural scrolling on, if remote scrolling comes out backwards."))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker(L("Cursor pointer scale"), selection: Binding(
                    get: { model.cursorScale },
                    set: { model.setCursorScale($0) })) {
                    ForEach(SettingsModel.cursorScalePresets, id: \.0) { tag, label in
                        Text(label).tag(tag)
                    }
                    if !SettingsModel.cursorScalePresets.contains(where: { $0.0 == model.cursorScale }) {
                        Text(L("%@× (custom)", model.cursorScale)).tag(model.cursorScale)
                    }
                }
                Text(L("Raise this (e.g. 1.5× or 2.0×) to match your client’s display scale when a client upscales a fixed desktop resolution while drawing the pointer at 1:1 device pixels."))
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(L("App switching")) {
                Toggle(L("Option+Tab switches apps") + " (\(model.optionKeyHint)+Tab)", isOn: model.boolBinding("ALT_TAB_SWITCH"))
                Toggle(L("Option+Q quits apps") + " (\(model.optionKeyHint)+Q)", isOn: model.boolBinding("ALT_Q_QUIT"))
                if model.modifierLayout != "standard" {
                    Text(L("Left Alt+Tab sends Command+Tab after swapping. Windows may intercept some shortcuts."))
                        .font(.caption).foregroundColor(.secondary)
                }
                Toggle(L("App-switcher HUD overlay"), isOn: model.boolBinding("APP_SWITCHER_HUD"))
                Toggle(L("Un-minimize on Cmd+Tab"), isOn: model.boolBinding("UNMINIMIZE"))
            }
        }
    }
}

private struct ExcludeAppsView: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        let custom = model.excludeList().filter { bundle in
            !AppController.remapExcludeApps.contains { $0.0 == bundle }
        }
        Text(L("Keep Ctrl unmapped in these apps (e.g. editors with an embedded terminal, so Ctrl+C stays SIGINT). Standalone terminals are auto-excluded."))
            .font(.caption).foregroundColor(.secondary)
        ForEach(AppController.remapExcludeApps, id: \.0) { bundle, label in
            Toggle(label, isOn: Binding(
                get: { model.isExcluded(bundle) },
                set: { model.toggleExclude(bundle, $0) }))
        }
        ForEach(custom, id: \.self) { bundle in
            Toggle(bundle, isOn: Binding(
                get: { model.isExcluded(bundle) },
                set: { model.toggleExclude(bundle, $0) }))
        }
        HStack {
            Button(L("Add App…")) { model.addExcludeApp() }
            if !model.excludeList().isEmpty {
                Button(L("Clear List")) { model.setExcludeList([]) }
            }
        }
    }
}

/// Device names are saved by the virtual devices independently of the server configuration draft.
private struct DeviceNameEditor: View {
    let device: RedirectedDevice
    let isSample: Bool
    @State private var current: String?
    @State private var draft = ""
    @State private var busy = false
    @State private var saved = false
    @State private var error: String?

    private var name: String { draft.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool { !busy && !name.isEmpty && name != current }

    var body: some View {
        TextField(device == .camera ? L("Camera name") : L("Microphone name"), text: Binding(
            get: { draft },
            set: { draft = $0; saved = false; error = nil }
        ), prompt: Text(device.defaultName))
        .disabled(busy)
        .onSubmit { if canSave { Task { await update(to: draft) } } }
        HStack {
            Button(L("Save name")) { Task { await update(to: draft) } }
                .disabled(!canSave)
            Button(L("Reset to default")) { Task { await update(to: device.defaultName) } }
                .disabled(current == device.defaultName && draft == device.defaultName)
                .help(L("Restore “%@”", device.defaultName))
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button { Task { await update() } } label: {
                Label(L("Refresh name"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .help(L("Reload the current device name and discard edits to this field"))
        }
        .disabled(busy)
        .task {
            // A form row can reappear after scrolling. Preserve edits in progress.
            if isSample { current = device.defaultName; draft = device.defaultName }
            else if current == nil && draft.isEmpty { await update() }
        }
        if let error {
            Text(error).font(.caption).foregroundColor(.red).textSelection(.enabled)
        } else if saved {
            Text(L("Name saved. Reopen apps that still show the previous name."))
                .font(.caption).foregroundColor(.secondary)
        }
    }

    @MainActor private func update(to requested: String? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        saved = false
        do {
            let actual: String
            if let requested {
                actual = try await device.rename(to: requested)
            } else {
                actual = try await device.currentName()
            }
            current = actual
            draft = actual
            saved = requested != nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct RedirectionTab: View {
    @ObservedObject var model: SettingsModel
    /// Bumped after an install/remove so the driver status is re-read.
    @State private var micRefresh = 0
    @State private var scardRefresh = 0
    var body: some View {
        Group {
            Text(L("The connecting client must also opt in to each redirection.") + " " + L("Device names are saved separately without restarting the server."))
                .font(.caption).foregroundColor(.secondary)
            Section(L("Drive")) {
                Toggle(L("Drive redirection"), isOn: model.boolBinding("ENABLE_DRIVE_REDIRECTION"))
                Text(L("The client's drive mounts on the Mac as a real volume (read-write)."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section(L("Smart card")) {
                let status: AppController.SmartcardHandlerStatus = {
                    _ = scardRefresh
                    return model.isSample ? .notInstalled : model.controller.smartcardHandlerStatus()
                }()
                Toggle(L("Smart-card redirection"), isOn: model.boolBinding("ENABLE_SMARTCARD_REDIRECTION"))
                Button(status == .updateRequired ? L("Update Smart-Card Handler…")
                           : L("Install Smart-Card Handler…")) {
                    model.controller.installSmartcardHandler()
                    scardRefresh += 1
                }.disabled(model.isApplying)
                if status == .updateRequired {
                    Text(L("The installed handler is too old. Update it to use smart cards."))
                        .font(.caption)
                } else if status == .installed {
                    Text(L("Handler installed")).font(.caption)
                }
                Text(L("The handler must be installed once (needs admin + a USB trigger device)."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section(L("Camera")) {
                Toggle(L("Camera redirection"), isOn: model.boolBinding("ENABLE_CAMERA_REDIRECTION"))
                Button(L("Enable macrdp Camera…")) { model.controller.enableCameraRedirection() }
                    .disabled(model.isApplying)
                Text(L("Enable the camera extension once. Close apps using the camera before renaming it."))
                    .font(.caption).foregroundColor(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                DeviceNameEditor(device: .camera, isSample: model.isSample)
                    .disabled(model.isApplying)
            }
            Section(L("Microphone")) {
                let status: AppController.MicDriverStatus = {
                    _ = micRefresh
                    return model.isSample ? .installed : model.controller.micDriverStatus()
                }()
                Toggle(L("Microphone redirection"), isOn: model.boolBinding("ENABLE_MICROPHONE_REDIRECTION"))
                HStack {
                    Button(status == .updateAvailable ? L("Update macrdp Microphone…")
                               : L("Install macrdp Microphone…")) {
                        model.controller.installMicDriver()
                        micRefresh += 1
                    }
                    .disabled(status == .installed)
                    if status != .notInstalled {
                        Button(L("Remove…")) {
                            model.controller.removeMicDriver()
                            micRefresh += 1
                        }
                    }
                }.disabled(model.isApplying)
                Text(status == .notInstalled ? L("Driver not installed")
                        : status == .updateAvailable ? L("Driver installed. A newer version is available.")
                        : L("Driver installed"))
                    .font(.caption)
                if status != .notInstalled {
                    let sessionOnly: Bool? = {
                        _ = micRefresh
                        return model.isSample ? false : model.controller.micSessionOnly()
                    }()
                    Toggle(L("Show microphone only during a session"), isOn: Binding(
                        get: { sessionOnly ?? false },
                        set: { model.controller.setMicSessionOnly($0); micRefresh += 1 }))
                        .disabled(sessionOnly == nil || model.isApplying)
                    Text(sessionOnly == nil
                         ? L("Update macrdp Microphone to use this.")
                         : L("Show the device during redirection or recording. This takes effect immediately. Some apps may need to select it again."))
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(L("Installing the microphone driver requires administrator access and briefly interrupts sound. Other accounts on this Mac can listen to the live stream."))
                    .font(.caption).foregroundColor(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                DeviceNameEditor(device: .microphone, isSample: model.isSample)
                    .disabled(model.isApplying).id(micRefresh)
            }
        }
    }
}

private struct AdvancedTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        // Sections only: the Media or Advanced pane supplies the Form.
        Group {
            Section(L("UDP multitransport")) {
                Toggle(L("Offer UDP multitransport"), isOn: model.boolBinding("ENABLE_UDP_MULTITRANSPORT"))
                // The caption is the toggle's second line so it wraps (a separate
                // Text row was cut to one line here).
                Toggle(isOn: model.boolBinding("UDP_MIGRATE_EGFX")) {
                    Text(L("Move video onto UDP (experimental, clean link only)"))
                    Text(L("Moving video onto the reliable UDP tunnel helps on a clean, low-latency link. Under packet loss the picture can stall for a few seconds until it moves back to TCP. Auto-enables H.264. High-latency links never get UDP."))
                }
                .disabled(!model.bool("ENABLE_UDP_MULTITRANSPORT"))
            }
            Section(L("Diagnostics")) {
                Toggle(L("Live statistics endpoint"), isOn: model.boolBinding("STATS_ENDPOINT"))
                Text(L("Lets the Status tab show live video bitrate, link RTT and frame-rate. A private socket only your account can read; read-only, no disk writes. Takes effect after Apply."))
                    .font(.caption).foregroundColor(.secondary)
            }
            if model.capabilities?.keys.contains("RELAY_SOCKET") == true {
                Section(L("Local relay")) {
                    let flags = try? ExtraFlags(model.string("EXTRA_FLAGS"))
                    let overridden = flags?.contains("--relay-socket") == true
                    Toggle(L("Accept connections from a local relay"),
                           isOn: overridden ? .constant(true) : model.boolBinding("RELAY_SOCKET"))
                        .disabled(overridden)
                    Text(overridden
                        ? L("Remove --relay-socket from Extra flags to edit this setting here.")
                        : L("For a tunnel or reverse proxy running on this Mac: it forwards connections through a private socket and tells macrdp each client's real address, so sign-in limits and the audit log see the actual client. Only your account can use the socket. Takes effect after Apply."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section(L("Extra flags")) {
                TextField(L("Extra flags"), text: model.stringBinding("EXTRA_FLAGS"), prompt: Text(L("e.g. --bitrate 6")))
                Text(L("Passed verbatim to the server for anything not covered above."))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section {
                Button(L("Edit config.env Directly…")) { model.controller.editConfig() }
                    .disabled(model.isApplying)
                Button(L("Open Logs")) { model.controller.openLogs() }
            }
        }
    }
}

private struct PermissionsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Group {
            PermissionSummary(model: model.controller.setupModel, isSample: model.isSample)
            Section(L("Full Disk Access (optional)")) {
                Text(L("To copy protected files from Mac to Windows, add macrdp.app in System Settings, enable access and restart the server."))
                    .font(.caption).foregroundColor(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Open Full Disk Access…")) { model.controller.openFullDiskAccess() }
                    Button(L("Show macrdp.app in Finder")) { model.controller.revealServerForPermissions() }
                }
            }
        }
    }
}

private struct PermissionSummary: View {
    @ObservedObject var model: SetupModel
    let isSample: Bool

    var body: some View {
        Section(L("Permissions")) {
            row(L("Screen Recording"), .screen)
            row(L("Accessibility"), .accessibility)
            HStack {
                Button(L("Setup Guide…")) { model.controller.showSetupGuide() }
                Spacer()
                if model.running && model.needsRestart && model.granted {
                    Button(L("Restart Server…")) { model.restart() }
                }
                Button(L("Refresh Status")) { model.request(.check) }
                    .disabled(!model.canRequest(.check))
            }
            GuidePreference()
            Text(hint).font(.caption).foregroundColor(.secondary)
        }
        .onAppear { if !isSample { model.request(.check) } }
    }

    private var hint: String {
        if let hint = model.permissionHint { return hint }
        return L("The server reports its own permissions. Use the setup guide to add macrdp.app.")
    }

    private func row(_ name: String, _ action: PermissionAction) -> some View {
        HStack {
            Text(name)
            Spacer()
            PermissionActions(model: model, action: action)
        }
    }
}

// MARK: - Status (live, read-only)

/// Process-level stats sampled from `ps` (no server change needed).
struct ServerStats {
    let running: Bool
    let pid: Int
    let uptime: String
    let rssMB: Double
    let cpu: Double
    let memPct: Double
    static let stopped = ServerStats(running: false, pid: 0, uptime: "", rssMB: 0, cpu: 0, memPct: 0)
}

/// An observed TCP peer; it may still be authenticating and has no verified identity.
struct ConnectionInfo {
    let connected: Bool
    let ip: String?
    static let none = ConnectionInfo(connected: false, ip: nil)
}

/// Live H.264 telemetry from the server's opt-in stats endpoint.
struct LiveStats {
    let bitrateBps: Int
    let ceilingBps: Int
    let rttMs: Int
    let queueMs: Int
    let fps: Int
    let frames: Int
    let adaptive: Bool
}

private struct StatusView: View {
    @ObservedObject var model: SettingsModel
    @State private var stats: ServerStats = .stopped
    @State private var conn: ConnectionInfo = .none
    @State private var live: LiveStats?
    @State private var displayStatus: DisplaySnapshot?
    @State private var displayError: String?
    @State private var refreshing = false
    // Only ticks while this pane is on screen (subscription cancels on disappear).
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section(L("Server")) {
                HStack {
                    Text(L("Status"))
                    Spacer()
                    Text(model.isRestarting ? L("Saved — restarting server…") :
                        (stats.running ? L("Running (PID %@)", String(stats.pid)) : L("Stopped")))
                        .foregroundColor(.secondary).textSelection(.enabled)
                    if model.isApplying {
                        ProgressView().controlSize(.small)
                    } else if stats.running {
                        Button(L("Restart")) { act { $0.restart() } }
                        Button(L("Stop")) { act { $0.stop() } }
                    } else {
                        Button(L("Start")) { act { $0.start() } }
                    }
                }
                if stats.running {
                    row(L("Uptime"), stats.uptime.isEmpty ? "—" : stats.uptime)
                    row(L("Memory"), L("%@ MB (%@% of RAM)", String(format: "%.0f", stats.rssMB),
                                         String(format: "%.1f", stats.memPct)))
                    row(L("CPU"), String(format: "%.1f%%", stats.cpu))
                }
            }
            Section(L("Remote display — reported by server")) {
                if let d = displayStatus {
                    row(L("Server startup"), d.startup["phase"] as? String ?? L("Unknown"))
                    row(L("Display state"), d.phase ?? L("Unknown"))
                    row(L("Client-requested pixels"), d.dimensions("requested"))
                    row(L("Client-requested scale"), d.scale("requested"))
                    row(L("RDP output pixels"), d.dimensions("wire"))
                    row(L("Mac workspace (points)"), d.dimensions("actual", width: "points_width", height: "points_height"))
                    Text(L("At 200% HiDPI, macOS may show 1080p while RDP transmits 3840 × 2160 pixels.")).font(.caption).foregroundColor(.secondary)
                    row(L("Mac backing pixels"), d.dimensions("actual", width: "backing_width", height: "backing_height"))
                    row(L("Remote interface scale"), d.scale("actual"))
                    row(L("Mac rendering scale"), d.scale("actual", key: "backing_scale_percent"))
                    row(L("Native pixel capture"), ((d.display["actual"] as? [String: Any])?["native_capture"] as? Bool).map { $0 ? L("Yes") : L("No") } ?? L("Unknown"))
                    if d.phase == "idle" {
                        Text(L("No display request has been applied in this session.")).font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                    if d.phase == "degraded", let reason = d.display["fallback_reason"] as? String {
                        Text(reason).font(.caption).foregroundColor(.orange)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(displayError ?? L("Waiting for status…")).font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    Text(L("Requested settings are not proof of the active display mode.")).font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(L("Audio — reported by server")) {
                if let audio = displayStatus?.object["audio"] as? [String: Any] {
                    row(L("Capture state"), audio["phase"] as? String ?? L("Unknown"))
                    row(L("Capture mode"), (audio["remote_only"] as? Bool).map { $0 ? L("Remote only") : L("Local and remote") } ?? L("Not negotiated"))
                    if let error = audio["last_error"] as? String {
                        Text(error).font(.caption).foregroundColor(.orange)
                    }
                    Text(L("Capture state does not confirm that the client can hear sound.")).font(.caption).foregroundColor(.secondary)
                } else { Text(L("Audio status unavailable in this server build.")).font(.caption) }
            }
            Section(L("Connection")) {
                if let connected = displayStatus?.object["connected"] as? Bool {
                    row(L("RDP session"), connected ? L("Connected (server reported)") : L("Disconnected (server reported)"))
                    row(L("Client identity"), L("Unknown"))
                } else {
                    Text(conn.connected ? L("TCP connection detected. RDP session unverified.") : L("No TCP connection detected. RDP session unknown."))
                        .foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                if let ip = conn.ip { row(L("Observed TCP peer"), ip) }
                Text(L("Client support for live resolution changes is unknown until it sends a request."))
                    .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            if displayStatus?.object["connected"] as? Bool == true {
                Section(L("Video (H.264)")) {
                    if let l = live {
                        row(L("Bitrate"), bitrateText(l))
                        row(L("Frame rate"), "\(l.fps) fps")
                        if l.rttMs > 0 { row(L("Link RTT"), "\(l.rttMs) ms") }
                        if l.adaptive { row(L("Standing queue"), "\(l.queueMs) ms") }
                        row(L("Frames sent"), "\(l.frames)")
                    } else {
                        Text(L("Turn on “Live statistics endpoint” in Advanced (then Apply) to see bitrate, link RTT and frame-rate here. Shown only over H.264."))
                            .font(.caption).foregroundColor(.secondary)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(tick) { _ in refresh() }
    }

    /// Runs a menu action (start/stop/restart) and refreshes once the server
    /// has had a moment to change state.
    private func act(_ action: (AppController) -> Void) {
        action(model.controller)
        model.objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { refresh() }
    }

    private func refresh() {
        guard !model.isSample, !refreshing else { return }
        refreshing = true
        // Gather off the main thread — serverStats/currentConnection/liveStats each
        // shell out (launchctl/ps/lsof/nc); doing that on the main thread every 2 s
        // would jank the UI. Publish the results back on main.
        let controller = model.controller
        DispatchQueue.global(qos: .utility).async {
            let s = controller.serverStats()
            let c = controller.currentConnection()
            let display = Result { try controller.displaySnapshot() }
            DispatchQueue.main.async {
                stats = s
                conn = c
                refreshing = false
                switch display {
                case .success(let snapshot) where snapshot.pid == s.pid && s.running:
                    displayStatus = snapshot; displayError = nil
                    live = controller.liveStats(from: snapshot.object)
                case .success:
                    displayStatus = nil; live = nil; displayError = L("Waiting for the current server’s display status.")
                case .failure(let error):
                    displayStatus = nil; live = nil; displayError = error.localizedDescription
                }
            }
        }
    }

    private func bitrateText(_ l: LiveStats) -> String {
        let mbps = Double(l.bitrateBps) / 1_000_000
        if l.adaptive, l.ceilingBps > 0 {
            return L("%@ Mbps (ceiling %@)", String(format: "%.1f", mbps),
                     String(format: "%.0f", Double(l.ceilingBps) / 1_000_000))
        }
        return String(format: "%.1f Mbps", mbps)
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
            Spacer()
            Text(value).foregroundColor(.secondary).textSelection(.enabled)
        }
    }
}

// MARK: - Stats gathering (controller-side, no server change)

extension AppController {
    /// Live RSS / CPU / uptime of the server process (via `ps`).
    func serverStats() -> ServerStats {
        guard let pid = agentState().pid else { return .stopped }
        let out = run("/bin/ps", ["-o", "rss=,%cpu=,etime=,%mem=", "-p", String(pid)])
        let f = out.stdout.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        guard f.count >= 4 else {
            return ServerStats(running: true, pid: pid, uptime: "—", rssMB: 0, cpu: 0, memPct: 0)
        }
        return ServerStats(
            running: true, pid: pid, uptime: f[2],
            rssMB: (Double(f[0]) ?? 0) / 1024, cpu: Double(f[1]) ?? 0, memPct: Double(f[3]) ?? 0)
    }

    /// An observed TCP peer, not proof of an authenticated RDP session.
    func currentConnection() -> ConnectionInfo {
        guard let pid = agentState().pid else { return .none }
        let port = (readConfig()["BIND"] ?? "127.0.0.1:3390").split(separator: ":").last.map(String.init) ?? "3390"
        let out = run("/usr/sbin/lsof", ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:ESTABLISHED"])
        var ip: String?
        for raw in out.stdout.split(separator: "\n") {
            let line = String(raw)
            guard let arrow = line.range(of: "->") else { continue }
            // The RDP client connection is the one whose LOCAL endpoint is the RDP
            // port (loopback helper channels have other local ports).
            guard line[..<arrow.lowerBound].hasSuffix(":\(port)") else { continue }
            let remote = line[arrow.upperBound...].split(whereSeparator: { $0.isWhitespace }).first ?? ""
            if let colon = remote.lastIndex(of: ":") {
                let host = String(remote[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if !host.isEmpty { ip = host; break }
            }
        }
        guard let clientIP = ip else { return .none }
        return ConnectionInfo(connected: true, ip: clientIP)
    }

    /// H.264 telemetry from the same process-checked status snapshot as display state.
    func liveStats(from o: [String: Any]) -> LiveStats? {
        guard (o["frames_sent"] as? NSNumber)?.intValue ?? 0 > 0 else { return nil }
        func int(_ k: String) -> Int { (o[k] as? NSNumber)?.intValue ?? 0 }
        func bool(_ k: String) -> Bool { (o[k] as? NSNumber)?.boolValue ?? false }
        return LiveStats(
            bitrateBps: int("bitrate_bps"), ceilingBps: int("ceiling_bps"),
            rttMs: int("rtt_ms"), queueMs: int("queue_delay_ms"),
            fps: int("fps"), frames: int("frames_sent"), adaptive: bool("adaptive"))
    }
}
