import Carbon.HIToolbox

/// System-wide hotkey via Carbon `RegisterEventHotKey`: works without the Accessibility permission
/// (unlike `NSEvent.addGlobalMonitorForEvents` for key events). One hotkey is enough for the spike.
final class GlobalHotKey {
    private static var action: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// ⌥Space by default. Returns nil if the combination is already taken.
    init?(keyCode: Int = kVK_Space, modifiers: Int = optionKey, action: @escaping () -> Void) {
        Self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon delivers hotkey events on the main thread.
            MainActor.assumeIsolated { GlobalHotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handlerRef)
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x5642_4C42), id: 1) // "VBLB"
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0,
                                  &hotKeyRef) == noErr else {
            RemoveEventHandler(handlerRef)
            return nil
        }
    }

    isolated deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
