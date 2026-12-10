import AppKit
import Carbon.HIToolbox

/// Little OpenArch's shortcut (⌥⌘N, or the user's own from Settings ›
/// Tastatur) works in every app, as in Arc. While OpenArch is in front the
/// menu has the key as before; only while another app is in front is it a
/// system-wide hotkey. A Carbon hotkey needs no accessibility permission.
@MainActor
enum LittleOpenArchHotKey {
    private static weak var app: AppDelegate?
    private static var hotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    private static var observers: [NSObjectProtocol] = []

    static func install(app: AppDelegate) {
        self.app = app
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon calls the application target's handlers on the main thread.
            MainActor.assumeIsolated { LittleOpenArchHotKey.app?.openLittleOpenArchFromAnywhere() }
            return noErr
        }, 1, &spec, nil, &handler)
        let center = NotificationCenter.default
        for name in [NSApplication.didResignActiveNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { update() }
            })
        }
        update()
    }

    /// Registers the hotkey while another app is in front and the setting is
    /// on; the keyboard layout and the shortcut are read anew each time.
    static func update() {
        if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        guard let app, app.library?.settings.littleOpenArchEverywhere == true, !NSApp.isActive,
              let menu = NSApp.mainMenu, let item = item(in: menu),
              let shortcut = KeyShortcut(item: item), let code = keyCode(for: shortcut.key) else { return }
        var modifiers: UInt32 = 0
        if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
        let id = EventHotKeyID(signature: OSType(0x4F41_4C4F), id: 1) // "OALO"
        var ref: EventHotKeyRef?
        if RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr {
            hotKey = ref
        }
    }

    /// Whether the hotkey is registered right now (self-test).
    static var isRegistered: Bool { hotKey != nil }

    private static func item(in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if let submenu = item.submenu, let found = self.item(in: submenu) { return found }
            if item.action == #selector(AppDelegate.newLittleOpenArch(_:)), !item.keyEquivalent.isEmpty { return item }
        }
        return nil
    }

    /// The key code that types |key| on the current keyboard layout (so ⌥⌘N
    /// is the N key on QWERTZ, AZERTY or Dvorak alike).
    static func keyCode(for key: String) -> UInt32? {
        let special: [String: Int] = ["\u{F700}": kVK_UpArrow, "\u{F701}": kVK_DownArrow, "\u{F702}": kVK_LeftArrow,
                                      "\u{F703}": kVK_RightArrow, "\t": kVK_Tab, " ": kVK_Space, "\r": kVK_Return,
                                      "\u{1B}": kVK_Escape, "\u{7F}": kVK_Delete, "\u{F728}": kVK_ForwardDelete]
        if let code = special[key] { return UInt32(code) }
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()]
        for source in sources.compactMap({ $0?.takeRetainedValue() }) {
            guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else { continue }
            let found = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout -> UInt32? in
                for code in 0..<128 {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var characters = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                                                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                                &deadKeys, characters.count, &length, &characters)
                    if status == noErr, length > 0,
                       String(utf16CodeUnits: characters, count: length).lowercased() == key {
                        return UInt32(code)
                    }
                }
                return nil
            }
            if let found { return found }
        }
        return nil
    }
}
