/// One entry of macOS's symbolic hotkey table (`CopySymbolicHotKeys`), as plain values.
public struct SymbolicHotKey: Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32  // Carbon modifier mask
    public let enabled: Bool

    public init(keyCode: UInt32, modifiers: UInt32, enabled: Bool) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.enabled = enabled
    }
}

/// The key code of macOS's Touch Bar screenshot shortcuts, ⌘⇧ and ⌃⌘⇧ with it: 7 (26) in a table
/// that lists ⌃⌘⇧7, as macOS 27.4's does, where ⌘⇧6 is Ask Siri about selected area; else 6 (22).
/// The table lists them as enabled on every Mac, but only a Mac with a Touch Bar acts on them.
private func touchBarKeyCode(in table: [SymbolicHotKey]) -> UInt32 {
    table.contains { $0.keyCode == 26 && $0.modifiers == 4864 } ? 26 : 22
}

/// True when an enabled system shortcut already owns this key + modifiers. Carbon's
/// RegisterEventHotKey does not see these, so the combination would register "successfully"
/// while the system acts on the press instead. The Touch Bar screenshot shortcuts never count.
/// The table sets the fn bit on arrow- and F-key entries, which a binding never carries, so
/// only the bits a binding can hold are compared.
public func systemShortcutHolds(keyCode: UInt32, modifiers: UInt32, in table: [SymbolicHotKey])
    -> Bool
{
    if [768, 4864].contains(modifiers), keyCode == touchBarKeyCode(in: table) { return false }
    return table.contains {
        $0.enabled && $0.keyCode == keyCode
            && $0.modifiers & HotKeyBinding.modifierMask == modifiers
    }
}
