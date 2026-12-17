import AppKit
import SwiftUI

extension Hook {
    var title: String {
        switch self {
        case .press: return "按下"
        case .lift: return "抬起"
        case .swipe: return "下滑"
        }
    }

    var image: String {
        switch self {
        case .press: return "hand.tap"
        case .lift: return "hand.raised"
        case .swipe: return "arrow.down"
        }
    }

    func detail(fingers: FingerCount) -> String {
        switch self {
        case .press: return "实体按下，同时接触达到\(fingers.label)"
        case .lift: return "按下后，最后一根手指离开"
        case .swipe: return "\(fingers.label)轻触并向下滑动"
        }
    }
}

final class ShortcutRecorder: ObservableObject {
    @Published private(set) var active: Hook?

    private let service: GestureService
    private var monitor: Any?
    private var mods: [Modifier] = []
    private var largestChord: [Modifier] = []

    init(service: GestureService) { self.service = service }

    func begin(_ hook: Hook) {
        cancel()
        service.resetActions()
        service.capturing = true
        active = hook
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, let active = self.active else { return event }

            self.mods = Modifier.active(in: event.modifierFlags, retaining: self.mods)
            if event.type == .flagsChanged {
                if self.mods.count > self.largestChord.count { self.largestChord = self.mods }
                if self.mods.isEmpty && !self.largestChord.isEmpty {
                    self.store(Shortcut(key: nil, modifiers: self.largestChord), for: active)
                }
            } else if !event.isARepeat {
                self.store(Shortcut(event: event, modifiers: self.mods), for: active)
            }
            return nil
        }
    }

    func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        active = nil
        mods = []
        largestChord = []
        service.capturing = false
    }

    private func store(_ value: Shortcut, for hook: Hook) {
        service.preferences.bindings[hook] = value
        cancel()
    }
}

struct SettingsView: View {
    @ObservedObject var service: GestureService
    @ObservedObject var preferences: Preferences
    @ObservedObject var recorder: ShortcutRecorder
    let showPermissionGuide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Picker("手势指数量", selection: Binding(get: { preferences.fingerCount }, set: service.setFingerCount)) {
                ForEach(FingerCount.allCases, id: \.self) { count in
                    Text(count.label).tag(count)
                }
            }
            .pickerStyle(.segmented)
            .disabled(recorder.active != nil)

            VStack(spacing: 0) {
                ForEach(Hook.allCases, id: \.self) { hook in
                    hookRow(hook)
                    if hook != .swipe { Divider().padding(.leading, 51) }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))

            Toggle("按下快捷键保持到最后一指离开", isOn: $preferences.bindings.holdPress)
                .disabled(preferences.bindings.press == nil)

            if recorder.active != nil {
                Text("录制时按下组合键。仅使用修饰键时，松开后保存。点击「取消录制」退出。")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            } else {
                Text(preferences.fingerCount == .three
                     ? "系统手势可使用四指。三指下滑在全部抬起后触发。"
                     : "如果下滑同时打开应用窗口，可将本 App 改为三指，系统手势设为四指。")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            }
        }
        .padding(24)
        .frame(width: 570, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(appDisplayName)
                .font(.system(size: 25, weight: .semibold))
            HStack(spacing: 8) {
                Circle()
                    .fill(service.status == .active ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(service.status.rawValue)
                    .foregroundStyle(.secondary)
                    .font(.callout)

                Spacer()
                Button(service.accessibilityGranted ? "权限引导…" : "授权引导…", action: showPermissionGuide)
                if service.accessibilityGranted || !service.enabled {
                    Button(service.enabled ? "暂停手势" : "启用手势", action: service.toggle)
                }
            }
        }
    }

    private func hookRow(_ hook: Hook) -> some View {
        let shortcut = preferences.bindings[hook]
        let title = preferences.fingerCount.label + hook.title
        return HStack(spacing: 12) {
            Image(systemName: hook.image)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 25)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(hook.detail(fingers: preferences.fingerCount)).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Text(shortcut?.display ?? "未设置")
                .font(.system(.body, design: .monospaced))
                .padding(.vertical, 3)
                .padding(.horizontal, 7)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("\(title)快捷键 \(shortcut?.display ?? "未设置")")
            Button(recorder.active == hook ? "取消录制" : "录制") {
                if recorder.active == hook { recorder.cancel() } else { recorder.begin(hook) }
            }
            .accessibilityLabel(recorder.active == hook ? "取消录制\(title)快捷键" : "录制\(title)快捷键")
            Button {
                if recorder.active == hook { recorder.cancel() }
                preferences.bindings[hook] = nil
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
            .disabled(shortcut == nil)
            .help("清除\(title)快捷键")
            .accessibilityLabel("清除\(title)快捷键")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }
}
