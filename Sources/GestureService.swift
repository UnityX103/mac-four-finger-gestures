import AppKit
import ApplicationServices
import SwiftUI

final class Preferences: ObservableObject {
    @Published fileprivate(set) var fingerCount: FingerCount {
        didSet { UserDefaults.standard.set(fingerCount.rawValue, forKey: "fingerCount") }
    }

    @Published var bindings: Bindings {
        didSet {
            if let data = try? JSONEncoder().encode(bindings) {
                UserDefaults.standard.set(data, forKey: "bindings")
            }
        }
    }

    init() {
        let storedCount = UserDefaults.standard.integer(forKey: "fingerCount")
        fingerCount = Int32(exactly: storedCount).flatMap(FingerCount.init(rawValue:)) ?? .four
        if let data = UserDefaults.standard.data(forKey: "bindings"),
           let stored = try? JSONDecoder().decode(Bindings.self, from: data) {
            bindings = stored
        } else {
            bindings = Bindings()
        }
    }
}

final class GestureService: ObservableObject {
    static let shared = GestureService()

    enum Status: String {
        case permission = "等待辅助功能授权"
        case waiting = "正在连接触控板"
        case unavailable = "无法连接触控板"
        case eventTapUnavailable = "无法开启点击监听"
        case active = "手势已启用"
        case paused = "手势已暂停"
    }

    let preferences = Preferences()
    @Published private(set) var status: Status = .waiting
    @Published private(set) var enabled = true
    @Published private(set) var accessibilityGranted = false
    var capturing = false

    private let keyboard = Keyboard()
    private lazy var gestures = Gestures(fingerCount: preferences.fingerCount)
    private var scrollFilter = TrackpadScrollFilter()
    private var eventTap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var powerObservers: [NSObjectProtocol] = []
    private var pendingTopologyRefresh: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var sleeping = false
    private var sessionActive = true

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        powerObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sleeping = true
                self?.disconnect()
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sleeping = false
                self?.refresh()
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionActive = false
                self?.disconnect()
            },
            center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionActive = true
                self?.refresh()
            },
        ]
        _ = trackpad_watch_changes {
            GestureService.shared.scheduleTopologyRefresh()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func stop() {
        pendingTopologyRefresh?.cancel()
        pendingTopologyRefresh = nil
        trackpad_unwatch_changes()
        timer?.invalidate()
        timer = nil
        let center = NSWorkspace.shared.notificationCenter
        powerObservers.forEach { center.removeObserver($0) }
        powerObservers.removeAll()
        disconnect()
    }

    private func scheduleTopologyRefresh() {
        pendingTopologyRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingTopologyRefresh = nil
            self?.refresh()
        }
        pendingTopologyRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func toggle() {
        enabled.toggle()
        if !enabled { disconnect() }
        refresh()
    }

    func refresh() {
        if sleeping || !sessionActive { return }
        let granted = AXIsProcessTrusted()
        if accessibilityGranted != granted { accessibilityGranted = granted }
        guard enabled else {
            status = .paused
            return
        }
        guard granted else {
            if eventTap != nil { disconnect() }
            status = .permission
            return
        }
        if let eventTap, CFMachPortIsValid(eventTap) {
            if !CGEvent.tapIsEnabled(tap: eventTap) {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            if !trackpad_needs_reconnect() { return }
            disconnect()
        } else if eventTap != nil {
            disconnect()
        }
        connect()
    }

    func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func resetActions() {
        gestures = Gestures(fingerCount: preferences.fingerCount)
        keyboard.reset()
    }

    func setFingerCount(_ count: FingerCount) {
        guard count != preferences.fingerCount else { return }
        preferences.fingerCount = count
        disconnect()
        refresh()
    }

    private func connect() {
        let eventTypes: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .scrollWheel,
        ]
        let mask = eventTypes.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                let service = Unmanaged<GestureService>.fromOpaque(context!).takeUnretainedValue()
                return service.intercept(type, event) ? nil : .passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            status = .eventTapUnavailable
            return
        }

        generation &+= 1
        let devices = trackpad_start({ device, count, swipe, generation in
            DispatchQueue.main.async {
                GestureService.shared.receive(device: device, count: count, swipe: swipe, generation: generation)
            }
        }, generation)
        guard devices > 0 else {
            CFMachPortInvalidate(tap)
            status = devices == 0 ? .waiting : .unavailable
            return
        }
        eventTap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        status = .active
    }

    private func disconnect() {
        generation &+= 1
        if let eventTap { CFMachPortInvalidate(eventTap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        eventTap = nil
        trackpad_stop()
        scrollFilter = TrackpadScrollFilter()
        resetActions()
    }

    private func receive(device: Int32, count: Int32, swipe: Int32, generation: UInt64) {
        guard self.generation == generation, eventTap != nil else { return }
        let fingerCount = preferences.fingerCount
        let actualSwipe = !capturing && swipe == fingerCount.rawValue && preferences.bindings.swipe != nil
        if let hook = gestures.frame(device: device, count: count, swipedDown: actualSwipe) {
            keyboard.run(preferences.bindings.actions(for: hook))
        } else if fingerCount == .four, swipe == 3, !capturing, !gestures.isHolding,
                  UserDefaults.standard.bool(forKey: "threeFingerAppExpose") {
            keyboard.run([.tap(Shortcut(key: 125, label: "↓", modifiers: [.leftControl]))])
        }
    }

    private func intercept(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // Keep contact counts for fingers already resting, but forget a potentially lost mouse-up.
            gestures.cancelClick()
            scrollFilter = TrackpadScrollFilter()
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return false
        case .scrollWheel:
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return false }
            return scrollFilter.suppress(event, contacts: trackpad_scroll_contacts())
        case .leftMouseDown, .rightMouseDown:
            guard !capturing, preferences.bindings.press != nil || preferences.bindings.lift != nil else { return false }
            let result = gestures.mouseDown(button: event.getIntegerValueField(.mouseEventButtonNumber))
            if let hook = result.hook { keyboard.run(preferences.bindings.actions(for: hook)) }
            return result.swallow
        case .leftMouseUp, .rightMouseUp, .leftMouseDragged, .rightMouseDragged:
            return gestures.mouseEvent(button: event.getIntegerValueField(.mouseEventButtonNumber),
                                       isUp: type == .leftMouseUp || type == .rightMouseUp)
        default:
            return false
        }
    }
}
