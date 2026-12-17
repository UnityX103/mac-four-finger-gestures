import AppKit
import CoreGraphics

enum Modifier: String, CaseIterable, Codable {
    case leftControl, rightControl, leftOption, rightOption
    case leftShift, rightShift, leftCommand, rightCommand

    var keyCode: CGKeyCode {
        switch self {
        case .leftControl: return 59
        case .rightControl: return 62
        case .leftOption: return 58
        case .rightOption: return 61
        case .leftShift: return 56
        case .rightShift: return 60
        case .leftCommand: return 55
        case .rightCommand: return 54
        }
    }

    var group: NSEvent.ModifierFlags {
        switch self {
        case .leftControl, .rightControl: return .control
        case .leftOption, .rightOption: return .option
        case .leftShift, .rightShift: return .shift
        case .leftCommand, .rightCommand: return .command
        }
    }

    var side: UInt {
        switch self {
        case .leftControl: return 0x0001
        case .rightControl: return 0x2000
        case .leftOption: return 0x0020
        case .rightOption: return 0x0040
        case .leftShift: return 0x0002
        case .rightShift: return 0x0004
        case .leftCommand: return 0x0008
        case .rightCommand: return 0x0010
        }
    }

    var symbol: String {
        switch group {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        default: return "⌘"
        }
    }

    var rightSide: Bool {
        switch self {
        case .rightControl, .rightOption, .rightShift, .rightCommand: return true
        default: return false
        }
    }

    var flags: CGEventFlags { CGEventFlags(rawValue: UInt64(group.rawValue | side)) }

    static func active(in flags: NSEvent.ModifierFlags, retaining previous: [Modifier]) -> [Modifier] {
        let groups: [[Modifier]] = [
            [.leftControl, .rightControl], [.leftOption, .rightOption],
            [.leftShift, .rightShift], [.leftCommand, .rightCommand],
        ]
        return groups.flatMap { variants -> [Modifier] in
            guard flags.contains(variants[0].group) else { return [] }
            let matching = variants.filter { flags.rawValue & $0.side != 0 }
            if !matching.isEmpty { return matching }
            let existing = variants.filter { previous.contains($0) }
            return existing.isEmpty ? [variants[0]] : existing
        }
    }
}

struct Shortcut: Codable, Equatable {
    let key: CGKeyCode?
    let label: String
    let modifiers: [Modifier]

    var display: String {
        let symbols = modifiers.map { ($0.rightSide ? "右" : "") + $0.symbol }.joined()
        return symbols + label
    }

    init(key: CGKeyCode?, label: String = "", modifiers: [Modifier] = []) {
        self.key = key
        self.label = label
        self.modifiers = modifiers
    }

    init(event: NSEvent, modifiers: [Modifier]) {
        let known: [CGKeyCode: String] = [
            36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 53: "Esc", 76: "数字键 ↩", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        let printable = event.charactersIgnoringModifiers?.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
        }
        let characters = printable.map { String(String.UnicodeScalarView($0)).uppercased() } ?? ""
        self.init(key: event.keyCode, label: known[event.keyCode] ??
                  (characters.isEmpty ? "键码 \(event.keyCode)" : characters), modifiers: modifiers)
    }
}

struct Bindings: Codable, Equatable {
    var press: Shortcut? = Shortcut(key: 50, label: "`", modifiers: [.leftOption, .leftShift])
    var lift: Shortcut?
    var swipe: Shortcut? = Shortcut(key: 36, label: "↩")
    var holdPress = true

    subscript(hook: Hook) -> Shortcut? {
        get {
            switch hook {
            case .press: return press
            case .lift: return lift
            case .swipe: return swipe
            }
        }
        set {
            switch hook {
            case .press: press = newValue
            case .lift: lift = newValue
            case .swipe: swipe = newValue
            }
        }
    }
}

enum KeyAction: Equatable {
    case hold(Shortcut), tap(Shortcut), release
}

extension Bindings {
    func actions(for hook: Hook) -> [KeyAction] {
        switch hook {
        case .press:
            return press.map { [holdPress ? .hold($0) : .tap($0)] } ?? []
        case .lift:
            return [.release] + (lift.map { [.tap($0)] } ?? [])
        case .swipe:
            return swipe.map { [.tap($0)] } ?? []
        }
    }
}

final class Keyboard {
    private let queue = DispatchQueue(label: "mac-four-finger-gestures.keyboard")
    private let source = CGEventSource(stateID: .hidSystemState)
    private var held: Shortcut?

    func run(_ actions: [KeyAction]) {
        guard !actions.isEmpty else { return }
        queue.async { [self] in
            for action in actions {
                switch action {
                case .hold(let key):
                    releaseHeld()
                    down(key)
                    held = key
                case .tap(let key):
                    down(key)
                    usleep(28_000)
                    up(key)
                case .release:
                    releaseHeld()
                }
            }
        }
    }

    func reset() { queue.sync { releaseHeld() } }

    private func releaseHeld() {
        if let held { up(held) }
        held = nil
    }

    private func down(_ key: Shortcut) {
        var flags: CGEventFlags = []
        for modifier in key.modifiers {
            flags.formUnion(modifier.flags)
            post(modifier.keyCode, true, flags, isModifier: true)
        }
        if let code = key.key {
            if !key.modifiers.isEmpty { usleep(20_000) }
            post(code, true, flags)
        }
    }

    private func up(_ key: Shortcut) {
        if let code = key.key { post(code, false, combinedFlags(key.modifiers)) }
        for i in key.modifiers.indices.reversed() {
            post(key.modifiers[i].keyCode, false, combinedFlags(key.modifiers.prefix(i)), isModifier: true)
        }
    }

    private func combinedFlags(_ mods: some Sequence<Modifier>) -> CGEventFlags {
        mods.reduce(into: CGEventFlags()) { $0.formUnion($1.flags) }
    }

    private func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags, isModifier: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        if isModifier { event.type = .flagsChanged }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
}

func testBindings() throws {
    let press = Shortcut(key: 100, label: "F8")
    let lift = Shortcut(key: 53, label: "Esc")
    let swipe = Shortcut(key: 36, label: "↩", modifiers: [.leftCommand])
    var bindings = Bindings(press: press, lift: lift, swipe: swipe, holdPress: true)
    precondition(bindings.actions(for: .press) == [.hold(press)])
    precondition(bindings.actions(for: .lift) == [.release, .tap(lift)])
    precondition(bindings.actions(for: .swipe) == [.tap(swipe)])
    bindings.holdPress = false
    precondition(bindings.actions(for: .press) == [.tap(press)])
    bindings[.press] = nil
    let decoded = try JSONDecoder().decode(Bindings.self, from: JSONEncoder().encode(bindings))
    precondition(bindings == decoded)
    precondition(decoded.actions(for: .press).isEmpty)
    bindings[.press] = Shortcut(key: nil, modifiers: [.rightOption])
    precondition(bindings.actions(for: .press) == [.tap(Shortcut(key: nil, modifiers: [.rightOption]))])
    let rightOption = NSEvent.ModifierFlags(rawValue: UInt(Modifier.rightOption.flags.rawValue))
    precondition(Modifier.active(in: rightOption, retaining: []) == [.rightOption])
    print("PASS: independent shortcuts, tap/hold, left/right modifiers and settings persistence.")
}
