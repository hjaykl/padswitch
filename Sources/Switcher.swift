import AppKit
import CoreBluetooth
import Foundation
import IOBluetooth
import Observation
import UserNotifications

enum NotifyMode: String, CaseIterable, Identifiable {
    case all, failures, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "Every switch"
        case .failures: "Failures only"
        case .off: "Off"
        }
    }
}

enum ClaimPhase: Equatable {
    case idle
    case handover    // fast retries right after the keyboard arrives
    case backingOff  // slower retries until `giveUpAfter`
}

struct ActivityEvent: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let failure: Bool
}

/// Moves the trackpad to whichever Mac the keyboard is typing on.
///
/// Apple trackpads keep a pairing with only one Mac at a time, so a switch
/// re-pairs it. The keyboard announces switches with hotkeys (see Hotkeys),
/// which also orders the handover: the old Mac lets go before the new one
/// takes it. Each Mac acts only on itself:
///   leave  -> delete this Mac's pairing (frees the trackpad), and keep it
///             disconnected for the timeout
///   arrive -> connect if this Mac still holds a working pairing, otherwise
///             pair over Bluetooth; retry every 2s for `timeout`, then after
///             30s, 1m, 2m and every 5m, giving up after 30 minutes
@MainActor @Observable
final class Switcher {
    // MARK: settings (persisted)

    var keyboardName: String { didSet { save(keyboardName, "keyboardName") } }
    /// Empty means "first paired device with Trackpad in its name".
    var trackpadAddress: String { didSet { save(trackpadAddress, "trackpadAddress") } }
    /// Last trackpad seen in Automatic mode. Needed because the trackpad drops
    /// out of the paired list once another Mac takes it.
    @ObservationIgnored private var knownTrackpad: String { didSet { save(knownTrackpad, "knownTrackpad") } }
    var timeout: Double { didSet { save(timeout, "timeout") } }
    var autoSwitch: Bool { didSet { save(autoSwitch, "autoSwitch") } }
    /// Whether the keyboard last announced it's typing on this Mac.
    private(set) var active: Bool { didSet { save(active, "active") } }
    var notifyMode: NotifyMode {
        didSet {
            save(notifyMode.rawValue, "notifyMode")
            if notifyMode != .off { requestNotificationPermission() }
        }
    }

    // MARK: live state

    private(set) var keyboard: [Devices.HID] = []
    private(set) var keyboardBattery: Int?
    private(set) var trackpadName: String?
    /// Connected with input working, not just a Bluetooth link.
    private(set) var trackpadConnected = false
    private(set) var trackpadPaired = false
    private(set) var trackpadBattery: Int?
    private(set) var phase = ClaimPhase.idle
    private(set) var problem: String?
    private(set) var events: [ActivityEvent] = []

    var keyboardPresent: Bool { !keyboard.isEmpty }
    var claiming: Bool { phase != .idle }

    static let backoff: [TimeInterval] = [30, 60, 120, 300]  // last one repeats
    static let giveUpAfter: TimeInterval = 30 * 60

    // MARK: internals

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let connector = Connector()
    @ObservationIgnored private let pairer = Pairer()
    @ObservationIgnored private var attemptIsPair = false
    /// Set when this Mac's pairing looks stale: the next attempt re-pairs.
    @ObservationIgnored private var needPair = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var hotkeys: Hotkeys?
    @ObservationIgnored private var claimStarted: Date?
    @ObservationIgnored private var backoffStep = 0
    @ObservationIgnored private var releaseUntil: Date?
    @ObservationIgnored private var releaseLogged = false
    @ObservationIgnored private var bounces = 0
    @ObservationIgnored private var lastConnected: Bool?
    @ObservationIgnored private var lastHID: Bool?
    @ObservationIgnored private var connectedSince: Date?
    @ObservationIgnored private var attemptStarted: Date?
    @ObservationIgnored private var nextAttempt = Date.distantPast

    init() {
        keyboardName = defaults.string(forKey: "keyboardName") ?? "Go60"
        trackpadAddress = defaults.string(forKey: "trackpadAddress") ?? ""
        knownTrackpad = defaults.string(forKey: "knownTrackpad") ?? ""
        timeout = defaults.object(forKey: "timeout") as? Double ?? 20
        autoSwitch = defaults.object(forKey: "autoSwitch") as? Bool ?? true
        notifyMode = NotifyMode(rawValue: defaults.string(forKey: "notifyMode") ?? "") ?? .failures
        active = defaults.object(forKey: "active") as? Bool ?? false

        if notifyMode != .off { requestNotificationPermission() }
        let names = Devices.paired().compactMap(\.name)
        Self.writeLog("started; Bluetooth authorization \(CBManager.authorization.rawValue) (3 = allowed); "
            + "\(names.count) paired: \(names.joined(separator: ", "))")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        hotkeys = Hotkeys(
            arrive: { [weak self] in MainActor.assumeIsolated { self?.keyboardArrived() } },
            leave: { [weak self] in MainActor.assumeIsolated { self?.keyboardLeft() } })
        resumeIfActive()
        tick()
    }

    // MARK: actions

    func claim() { startClaim(); tick() }
    func release() { startRelease(); tick() }

    func keyboardArrived() {
        active = true
        record("\(keyboardName) switched to this Mac")
        if autoSwitch { claim() }
    }

    func keyboardLeft() {
        active = false
        record("\(keyboardName) switched away")
        if autoSwitch { release() }
    }

    /// On launch and wake: if the keyboard was last typing here, get the trackpad back.
    private func resumeIfActive() {
        let hid = trackpadDevice()?.addressString.map(Devices.hidPresent) ?? false
        if autoSwitch && active && !hid { startClaim() }
    }

    private func startClaim() {
        problem = nil
        claimStarted = Date()
        backoffStep = 0
        releaseUntil = nil
        nextAttempt = .distantPast
        needPair = false
        phase = .handover
    }

    private func stopClaim() {
        phase = .idle
        attemptStarted = nil
        pairer.cancel()
    }

    private func startRelease() {
        stopClaim()
        releaseUntil = Date() + max(timeout, 10)
        releaseLogged = false
        bounces = 0
    }

    private func willSleep() {
        if claiming { record("Mac sleeping, stopped looking for trackpad") }
        stopClaim()
    }

    private func didWake() {
        resumeIfActive()
    }

    func trackpadDevice() -> IOBluetoothDevice? {
        if !trackpadAddress.isEmpty { return IOBluetoothDevice(addressString: trackpadAddress) }
        if let d = Devices.paired().first(where: { ($0.name ?? "").localizedCaseInsensitiveContains("trackpad") }),
           let a = d.addressString {
            if knownTrackpad != a { knownTrackpad = a }
            return d
        }
        return knownTrackpad.isEmpty ? nil : IOBluetoothDevice(addressString: knownTrackpad)
    }

    /// Deletes this Mac's pairing, which frees an Apple trackpad for another
    /// Mac. `remove` is undocumented; without it, just disconnect.
    @discardableResult
    private func unpair(_ d: IOBluetoothDevice) -> Bool {
        let sel = Selector(("remove"))
        guard d.responds(to: sel) else {
            d.closeConnection()
            Self.writeLog("· can't unpair on this macOS, only disconnected")
            return false
        }
        d.perform(sel)
        return true
    }

    // MARK: loop

    private func tick() {
        ticks += 1
        let now = Date()

        // Without Bluetooth permission IOBluetooth silently sees no devices.
        switch CBManager.authorization {
        case .allowedAlways: if problem == Self.noPermission { problem = nil }
        case .notDetermined: requestBluetoothPermission()
        default:
            set(\.problem, Self.noPermission)
            return
        }

        let kb = Devices.hid(matching: keyboardName)
        let present = !kb.isEmpty
        let tp = trackpadDevice()
        let connected = tp?.isConnected() ?? false
        let changed = kb != keyboard || connected != trackpadConnected

        // Diagnostics: the Bluetooth link and the HID (input) device are separate;
        // the link can be up while no input arrives.
        let hid = tp?.addressString.map(Devices.hidPresent) ?? false
        if connected != lastConnected {
            if lastConnected != nil {
                if connected { connectedSince = now; Self.writeLog("· trackpad link up") }
                else {
                    let held = connectedSince.map { " after \(Int(now.timeIntervalSince($0)))s" } ?? ""
                    Self.writeLog("· trackpad link down\(held)")
                }
            }
            lastConnected = connected
        }
        if hid != lastHID {
            if lastHID != nil { Self.writeLog("· trackpad input device \(hid ? "appeared" : "gone")") }
            lastHID = hid
        }

        set(\.keyboard, kb)
        set(\.trackpadName, tp.map { $0.name ?? "Trackpad" })
        set(\.trackpadConnected, hid)
        set(\.trackpadPaired, tp?.isPaired() ?? false)
        if hid { set(\.problem, nil) }  // however it got connected, the problem is gone
        if tp != nil && problem == Self.notPaired { problem = nil }

        if changed || ticks % 30 == 1 {
            set(\.keyboardBattery, present ? Devices.battery(product: keyboardName) : nil)
            set(\.trackpadBattery, hid
                ? Devices.battery(product: "Trackpad", address: tp?.addressString) : nil)
        }

        // Claiming
        if phase != .idle {
            guard let tp else {
                fail(Self.notPaired)
                stopClaim()
                return
            }
            let elapsed = now.timeIntervalSince(claimStarted ?? now)
            let attemptAge = attemptStarted.map { now.timeIntervalSince($0) }
            if hid && elapsed >= 1 {
                record("Trackpad connected (\(Int(elapsed.rounded()))s)", notify: .all)
                problem = nil
                stopClaim()
            } else if connected && !hid && !attemptIsPair,
                      let since = connectedSince, now.timeIntervalSince(since) >= 6 {
                // The symptom of a stale pairing: link up, but no input.
                Self.writeLog("· link up but no input for 6s, will re-pair")
                tp.closeConnection()
                needPair = true
                attemptFinished()
            } else if let age = attemptAge, age < (attemptIsPair ? 30 : 15) {
                // waiting on an attempt in flight
            } else if attemptAge != nil && attemptIsPair {
                Self.writeLog("· pairing stalled, cancelling")
                pairer.cancel()
                attemptFinished()
            } else if elapsed >= timeout + Self.giveUpAfter {
                problem = "Trackpad not found"
                record("Stopped looking for trackpad after \(Int(Self.giveUpAfter / 60)) min", failure: true)
                stopClaim()
            } else if phase == .handover && elapsed >= timeout {
                // One notification per switch, here; the slow retries stay quiet.
                record("Trackpad not found, will keep trying", failure: true, notify: .failures)
                phase = .backingOff
                nextAttempt = now + Self.backoff[0]
            } else if now >= nextAttempt {
                if tp.isPaired() && needPair {
                    unpair(tp)
                    Self.writeLog("· removed this Mac's stale pairing")
                    nextAttempt = now + 1  // pair on the next tick
                } else if tp.isPaired() {
                    startConnect(tp)
                } else {
                    startPair(tp)
                }
            }
        }

        // Releasing
        if let until = releaseUntil {
            if now >= until {
                Self.writeLog("· release window over (\(bounces) bounce\(bounces == 1 ? "" : "s"))")
                releaseUntil = nil
            } else if !releaseLogged, let tp, connected || tp.isPaired() {
                let unpaired = unpair(tp)
                record(unpaired ? "Trackpad released (unpaired)" : "Trackpad released")
                releaseLogged = true
            } else if connected, let tp {
                let r = tp.closeConnection()
                bounces += 1
                Self.writeLog("· trackpad came back here, disconnecting again (#\(bounces), \(Self.code(r)))")
            }
        }
    }

    nonisolated static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/PadSwitch.log")

    nonisolated static func writeLog(_ text: String) {
        let line = "\(Date().ISO8601Format()) \(text)\n"
        print(line, terminator: ""); fflush(stdout)
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    nonisolated static func code(_ r: IOReturn) -> String {
        r == kIOReturnSuccess ? "ok" : String(format: "0x%08x", UInt32(bitPattern: r))
    }

    static let notPaired = "No trackpad found. Pair it with this Mac once."
    static let noPermission = "Bluetooth access not allowed"

    /// Creating a CBCentralManager is what makes macOS show the permission prompt.
    @ObservationIgnored private var central: CBCentralManager?
    private func requestBluetoothPermission() {
        if central == nil { central = CBCentralManager() }
    }

    private func startConnect(_ tp: IOBluetoothDevice) {
        attemptStarted = Date()
        attemptIsPair = false
        let r = connector.connect(tp) { [weak self] status in
            MainActor.assumeIsolated {
                Self.writeLog("· connect finished: \(Self.code(status))")
                // A paired Mac that can't connect may hold a stale pairing.
                if status != kIOReturnSuccess { self?.needPair = true }
                self?.attemptFinished()
            }
        }
        Self.writeLog("· connect attempt: \(Self.code(r))")
        if r != kIOReturnSuccess { needPair = true; attemptFinished() }
    }

    private func startPair(_ tp: IOBluetoothDevice) {
        attemptStarted = Date()
        attemptIsPair = true
        let r = pairer.start(tp) { [weak self] status in
            MainActor.assumeIsolated {
                Self.writeLog("· pairing finished: \(Self.code(status))")
                guard let self else { return }
                if status == kIOReturnSuccess {
                    self.needPair = false
                    if !tp.isConnected() { tp.openConnection() }
                }
                self.attemptFinished()
            }
        }
        Self.writeLog("· pairing started: \(Self.code(r))")
        if r != kIOReturnSuccess { attemptFinished() }
    }

    private func attemptFinished() {
        attemptStarted = nil
        attemptIsPair = false
        switch phase {
        case .handover:
            nextAttempt = Date() + 2
        case .backingOff:
            backoffStep += 1
            nextAttempt = Date() + Self.backoff[min(backoffStep, Self.backoff.count - 1)]
        case .idle:
            break
        }
    }

    // MARK: helpers

    private func set<T: Equatable>(_ kp: ReferenceWritableKeyPath<Switcher, T>, _ v: T) {
        if self[keyPath: kp] != v { self[keyPath: kp] = v }
    }

    private func save(_ v: Any, _ key: String) { defaults.set(v, forKey: key) }

    private func fail(_ text: String) {
        problem = text
        record(text, failure: true, notify: .failures)
    }

    /// `notify` is the least chatty mode that still shows this event.
    private func record(_ text: String, failure: Bool = false, notify: NotifyMode? = nil) {
        events.append(ActivityEvent(text: text, failure: failure))
        Self.writeLog(text)
        if events.count > 20 { events.removeFirst(events.count - 20) }

        guard let notify, notifyMode != .off else { return }
        if notify == .failures || notifyMode == .all {
            let c = UNMutableNotificationContent()
            c.title = "PadSwitch"
            c.body = text
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
