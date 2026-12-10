import Carbon.HIToolbox

/// Global hotkeys via Carbon's RegisterEventHotKey, which needs no
/// Accessibility or Input Monitoring permission.
///
/// The keyboard sends these from a macro on its profile keys:
///   Ctrl+Opt+Cmd+F20 to the Mac it's leaving, then BT_SEL, then
///   Ctrl+Opt+Cmd+F19 to the Mac it's switching to.
final class Hotkeys {
    static let arriveLabel = "⌃⌥⌘F19"
    static let leaveLabel = "⌃⌥⌘F20"

    private static var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []

    init(arrive: @escaping () -> Void, leave: @escaping () -> Void) {
        Self.handlers = [1: arrive, 2: leave]

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            Hotkeys.handlers[id.id]?()
            return noErr
        }, 1, &spec, nil, nil)

        let mods = UInt32(controlKey | optionKey | cmdKey)
        for (id, key) in [(UInt32(1), kVK_F19), (UInt32(2), kVK_F20)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key), mods, EventHotKeyID(signature: OSType(0x5053_5743), id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) }
            else { Switcher.writeLog("couldn't register hotkey \(id == 1 ? Self.arriveLabel : Self.leaveLabel) (\(status))") }
        }
    }
}
