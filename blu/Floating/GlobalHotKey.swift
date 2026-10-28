import Carbon.HIToolbox

/// System-wide hotkey via Carbon `RegisterEventHotKey`: works without the Accessibility permission
/// (unlike `NSEvent.addGlobalMonitorForEvents` for key events). Reports press and release, so it also
/// serves push-to-talk.
final class GlobalHotKey {
    private struct Handlers {
        var pressed: () -> Void
        var released: (() -> Void)?
    }

    private static var handlers: [UInt32: Handlers] = [:]
    private static var nextId: UInt32 = 1
    private static var eventHandler: EventHandlerRef?
    private static let signature = OSType(0x5642_4C42) // "VBLB"

    private let id: UInt32
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?

    /// Returns nil if the combination is already taken by another app.
    init?(keyCode: Int = kVK_Space, modifiers: Int, onPress: @escaping () -> Void, onRelease: (() -> Void)? = nil) {
        guard Self.installHandler() else { return nil }
        id = Self.nextId
        Self.nextId += 1
        let hotKeyId = EventHotKeyID(signature: Self.signature, id: id)
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyId, GetApplicationEventTarget(), 0,
                                  &hotKeyRef) == noErr else { return nil }
        Self.handlers[id] = Handlers(pressed: onPress, released: onRelease)
    }

    // `isolated deinit` that touches `handlers` crashes the Swift 6.4 compiler. Once the key is unregistered
    // Carbon never reports its id again, so the stale handler entry is harmless.
    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
    }

    private static func installHandler() -> Bool {
        if eventHandler != nil { return true }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyId = EventHotKeyID()
            let read = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                         nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyId)
            guard read == noErr, hotKeyId.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon delivers hotkey events on the main thread.
            MainActor.assumeIsolated {
                guard let handlers = GlobalHotKey.handlers[hotKeyId.id] else { return }
                if pressed { handlers.pressed() } else { handlers.released?() }
            }
            return noErr
        }, specs.count, &specs, nil, &eventHandler)
        return status == noErr
    }
}
