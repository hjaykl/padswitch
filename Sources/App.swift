import ServiceManagement
import SwiftUI

@main
struct PadSwitchApp: App {
    private let switcher = Switcher()

    var body: some Scene {
        MenuBarExtra {
            MenuView(switcher: switcher)
        } label: {
            Image(systemName: switcher.iconName)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(switcher: switcher)
        }
    }
}

extension Switcher {
    var iconName: String {
        if problem != nil { return "exclamationmark.triangle" }
        switch phase {
        case .handover: return "keyboard.badge.ellipsis"
        case .backingOff: return "keyboard.badge.eye"
        case .idle: break
        }
        return active ? "keyboard.fill" : "keyboard"
    }

    var keyboardLine: String {
        guard let k = keyboard.first else { return "\(keyboardName): not connected" }
        return "\(keyboardName): " + (active ? "typing here" : "on another Mac")
            + " (\(k.transportLabel))" + percent(keyboardBattery)
    }

    var trackpadLine: String {
        guard trackpadName != nil else { return "Trackpad: not set up" }
        if trackpadConnected { return "Trackpad: connected" + percent(trackpadBattery) }
        switch phase {
        case .handover: return "Trackpad: connecting…"
        case .backingOff: return "Trackpad: not found, retrying"
        case .idle: return trackpadPaired ? "Trackpad: not connected" : "Trackpad: on another Mac"
        }
    }

    private func percent(_ v: Int?) -> String { v.map { " · \($0)%" } ?? "" }
}

struct MenuView: View {
    @Bindable var switcher: Switcher
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(switcher.keyboardLine)
        Text(switcher.trackpadLine)
        if let p = switcher.problem {
            Text("⚠︎ \(p)")
            if p == Switcher.noPermission {
                Button("Open Bluetooth Privacy Settings…") {
                    NSWorkspace.shared.open(URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                }
            }
        }
        Divider()
        Button("Claim Trackpad Now") { switcher.claim() }
            .disabled(switcher.trackpadConnected || switcher.claiming)
        Button("Release Trackpad") { switcher.release() }
            .disabled(!switcher.trackpadConnected)
        Divider()
        Toggle("Auto-switch", isOn: $switcher.autoSwitch)
        Menu("Recent Activity") {
            if switcher.events.isEmpty { Text("Nothing yet") }
            ForEach(switcher.events.reversed()) { e in
                Text("\(e.date.formatted(date: .omitted, time: .shortened))  \(e.failure ? "⚠︎ " : "")\(e.text)")
            }
        }
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit PadSwitch") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct SettingsView: View {
    @Bindable var switcher: Switcher
    // Plain State storage: the @State macro's plugin isn't in the Command Line Tools.
    private let paired = State<[(name: String, address: String)]>(initialValue: [])
    private let launchAtLogin = State(initialValue: SMAppService.mainApp.status == .enabled)
    private let loginError = State<String?>(initialValue: nil)

    var body: some View {
        Form {
            Section("Devices") {
                HStack {
                    TextField("Keyboard name contains", text: $switcher.keyboardName)
                    Menu("Pick") {
                        ForEach(paired.wrappedValue, id: \.address) { d in
                            Button(d.name) { switcher.keyboardName = d.name }
                        }
                    }
                    .fixedSize()
                }
                Picker("Trackpad", selection: $switcher.trackpadAddress) {
                    Text("Automatic").tag("")
                    ForEach(paired.wrappedValue, id: \.address) { d in
                        Text(d.name).tag(d.address)
                    }
                }
            }
            Section {
                LabeledContent("Switched to this Mac", value: Hotkeys.arriveLabel)
                LabeledContent("Switched away", value: Hotkeys.leaveLabel)
            } header: {
                Text("Keyboard signals")
            } footer: {
                Text("Make each profile key on your keyboard a macro: \(Hotkeys.leaveLabel), wait, "
                    + "switch profile, wait, \(Hotkeys.arriveLabel).")
            }
            Section("Switching") {
                Stepper("Fast retries for \(Int(switcher.timeout))s",
                        value: $switcher.timeout, in: 5...60, step: 5)
                Picker("Notifications", selection: $switcher.notifyMode) {
                    ForEach(NotifyMode.allCases) { Text($0.label).tag($0) }
                }
            }
            Section {
                Toggle("Launch at login", isOn: launchAtLogin.projectedValue)
                    .onChange(of: launchAtLogin.wrappedValue) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                            loginError.wrappedValue = nil
                        } catch {
                            loginError.wrappedValue = error.localizedDescription
                            launchAtLogin.wrappedValue = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError = loginError.wrappedValue {
                    Text(loginError).foregroundStyle(.red).font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .onAppear {
            paired.wrappedValue = Devices.paired()
                .compactMap { d in d.name.flatMap { n in d.addressString.map { (n, $0) } } }
                .sorted { $0.name < $1.name }
        }
    }
}
