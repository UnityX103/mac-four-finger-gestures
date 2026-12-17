import Foundation

enum Hook: String, CaseIterable, Codable {
    case press, lift, swipe
}

enum FingerCount: Int32, CaseIterable {
    case three = 3, four = 4

    var label: String { self == .three ? "三指" : "四指" }
}

struct Gestures {
    private struct Click {
        let button: Int64
        let swallowed: Bool
        var devices: Set<Int32>
    }

    private let fingerCount: FingerCount
    private var contacts: [Int32: Int32] = [:]
    private var oversizedDevices: Set<Int32> = []
    private var click: Click?
    private var pressedDevice: Int32?
    private var swipedDevices: Set<Int32> = []

    var isHolding: Bool { pressedDevice != nil }

    init(fingerCount: FingerCount = .four) {
        self.fingerCount = fingerCount
    }

    mutating func frame(device: Int32, count: Int32, swipedDown: Bool) -> Hook? {
        if count == 0 {
            contacts.removeValue(forKey: device)
            let wasOversized = oversizedDevices.remove(device) != nil
            swipedDevices.remove(device)
            click?.devices.remove(device)
            if pressedDevice == device {
                pressedDevice = nil
                return .lift
            }
            // The trackpad confirms a three-finger swipe only after all contacts end.
            if fingerCount == .three, swipedDown, !wasOversized, pressedDevice == nil { return .swipe }
            return nil
        }
        contacts[device] = count
        if fingerCount == .three, count > fingerCount.rawValue { oversizedDevices.insert(device) }
        guard canPress(on: device), pressedDevice == nil else { return nil }

        if click?.devices.contains(device) == true {
            pressedDevice = device
            return .press
        }
        if swipedDown {
            swipedDevices.insert(device)
            return .swipe
        }
        return nil
    }

    mutating func mouseDown(button: Int64) -> (swallow: Bool, hook: Hook?) {
        if let click { return (click.button == button && click.swallowed, nil) }
        let candidates = Set(contacts.keys)
        guard !candidates.isEmpty else { return (false, nil) }

        let matching = candidates.filter { canPress(on: $0) }
        if matching.count == 1, let device = matching.first {
            click = Click(button: button, swallowed: true, devices: [])
            guard pressedDevice == nil else { return (true, nil) }
            pressedDevice = device
            return (true, .press)
        }
        click = Click(button: button, swallowed: false, devices: candidates)
        return (false, nil)
    }

    private func canPress(on device: Int32) -> Bool {
        contacts[device] == fingerCount.rawValue && !oversizedDevices.contains(device) && !swipedDevices.contains(device)
    }

    mutating func cancelClick() { click = nil }

    mutating func mouseEvent(button: Int64, isUp: Bool) -> Bool {
        guard let click, click.button == button else { return false }
        if isUp { self.click = nil }
        return click.swallowed
    }
}

func testGestures() {
    var g = Gestures()
    precondition(g.frame(device: 0, count: 1, swipedDown: false) == nil)
    precondition(!g.mouseDown(button: 0).swallow)
    precondition(g.frame(device: 0, count: 3, swipedDown: false) == nil)
    precondition(g.frame(device: 0, count: 4, swipedDown: false) == .press)
    precondition(g.frame(device: 0, count: 4, swipedDown: true) == nil)
    precondition(!g.mouseEvent(button: 0, isUp: true))
    precondition(g.frame(device: 0, count: 1, swipedDown: false) == nil)
    precondition(g.frame(device: 0, count: 0, swipedDown: false) == .lift)
    precondition(g.frame(device: 0, count: 0, swipedDown: false) == nil)

    precondition(g.frame(device: 0, count: 4, swipedDown: false) == nil)
    let click = g.mouseDown(button: 0)
    precondition(click.swallow && click.hook == .press)
    precondition(g.frame(device: 1, count: 0, swipedDown: false) == nil)
    precondition(g.frame(device: 0, count: 0, swipedDown: false) == .lift)
    precondition(g.mouseEvent(button: 0, isUp: true))

    precondition(g.frame(device: 0, count: 4, swipedDown: true) == .swipe)
    precondition(g.frame(device: 0, count: 4, swipedDown: true) == nil)
    precondition(g.mouseDown(button: 0).hook == nil)
    precondition(!g.mouseEvent(button: 0, isUp: true))
    precondition(g.frame(device: 0, count: 0, swipedDown: false) == nil)

    precondition(g.frame(device: 0, count: 1, swipedDown: false) == nil)
    precondition(g.mouseDown(button: 0).hook == nil)
    precondition(!g.mouseEvent(button: 0, isUp: true))
    precondition(g.frame(device: 0, count: 4, swipedDown: false) == nil)
    precondition(g.frame(device: 0, count: 0, swipedDown: false) == nil)

    var three = Gestures(fingerCount: .three)
    precondition(three.frame(device: 0, count: 3, swipedDown: false) == nil)
    precondition(three.frame(device: 0, count: 0, swipedDown: true) == .swipe)
    precondition(three.frame(device: 0, count: 4, swipedDown: false) == nil)
    precondition(three.frame(device: 0, count: 3, swipedDown: false) == nil)
    precondition(!three.mouseDown(button: 0).swallow)
    precondition(!three.mouseEvent(button: 0, isUp: true))
    precondition(three.frame(device: 0, count: 0, swipedDown: false) == nil)

    precondition(three.frame(device: 0, count: 1, swipedDown: false) == nil)
    precondition(!three.mouseDown(button: 0).swallow)
    precondition(three.frame(device: 0, count: 3, swipedDown: false) == .press)
    precondition(three.frame(device: 0, count: 1, swipedDown: false) == nil)
    precondition(three.frame(device: 0, count: 0, swipedDown: true) == .lift)
    print("PASS: three- and four-finger press, all-fingers-off lift, and swipe separation.")
}
