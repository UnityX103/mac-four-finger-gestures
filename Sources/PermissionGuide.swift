import AppKit
import Combine
import SwiftUI

// Adapted from PermissionFlow UI/PermissionFlowPanelView.swift (MIT).
// See ThirdParty/PermissionFlow-LICENSE.txt.
private struct PermissionGuideView: View {
    let onClose: () -> Void
    let onDragStateChange: (Bool) -> Void
    let onDropAccepted: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 3) {
                Image(systemName: "arrowshape.up.fill")
                    .font(.system(size: 14, weight: .bold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("将 **\(appDisplayName)** 拖入列表，再打开旁边的开关。")
                    .font(.system(size: 14))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.primary, .secondary.opacity(0.35))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("关闭授权引导")
            }
            AppDragItemView(url: Bundle.main.bundleURL, onDragStateChange: onDragStateChange,
                            onDropAccepted: onDropAccepted)
                .frame(maxWidth: .infinity)
        }
        .padding(.top, 8)
        .padding(.bottom, 12)
        .padding(.horizontal, 12)
        .frame(width: 366, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(.primary.opacity(0.14), lineWidth: 1)
                )
        )
    }
}

private enum GuidePlacement {
    static let margin: CGFloat = 16

    static func origin(window: CGRect, guide: CGSize, within visible: CGRect) -> CGPoint? {
        let area = window.intersection(visible).insetBy(dx: margin, dy: margin)
        guard !area.isNull, area.width >= guide.width, area.height >= guide.height else { return nil }
        return CGPoint(x: area.maxX - guide.width, y: area.minY)
    }

    static func settingsFrame(primary: CGRect) -> CGRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map { Int($0.processIdentifier) })
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }

        // Quartz measures down from the primary display's top edge; AppKit measures up from its bottom.
        return windows.compactMap { window -> CGRect? in
            guard let pid = window[kCGWindowOwnerPID as String] as? Int, pids.contains(pid),
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 300, frame.height >= 200 else { return nil }
            return CGRect(x: frame.minX, y: primary.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        }.max { area($0) < area($1) }
    }

    static func screen(for window: CGRect, in screens: [NSScreen]) -> NSScreen? {
        screens.max { area($0.frame.intersection(window)) < area($1.frame.intersection(window)) }
    }

    private static func area(_ frame: CGRect) -> CGFloat {
        frame.isNull ? 0 : frame.width * frame.height
    }
}

final class PermissionGuide: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var positionTimer: Timer?
    private var permissionObserver: AnyCancellable?

    func show(service: GestureService) {
        service.refresh()
        service.openAccessibility()
        guard !service.accessibilityGranted else { return }

        if panel == nil {
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 366, height: 84),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            window.title = "辅助功能授权"
            let content = NSHostingView(rootView: PermissionGuideView(
                onClose: { [weak window] in window?.close() },
                onDragStateChange: { [weak window] dragging in
                    window?.ignoresMouseEvents = dragging
                    window?.alphaValue = dragging ? 0 : 1
                },
                onDropAccepted: { [weak window] in window?.close() }
            ))
            window.contentView = content
            window.setContentSize(content.fittingSize)
            window.isReleasedWhenClosed = false
            window.isFloatingPanel = true
            window.level = .floating
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            panel = window
        }

        permissionObserver = service.$accessibilityGranted
            .filter { $0 }
            .first()
            .sink { [weak self] _ in self?.panel?.close() }
        updatePosition()
        if positionTimer == nil {
            positionTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
                self?.updatePosition()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        permissionObserver = nil
        positionTimer?.invalidate()
        positionTimer = nil
    }

    private func updatePosition() {
        guard let panel, let primary = NSScreen.screens.first else { return }
        guard let target = GuidePlacement.settingsFrame(primary: primary.frame),
              let screen = GuidePlacement.screen(for: target, in: NSScreen.screens),
              let origin = GuidePlacement.origin(window: target, guide: panel.frame.size, within: screen.visibleFrame)
        else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }

        let current = panel.frame.origin
        if abs(current.x - origin.x) > 0.75 || abs(current.y - origin.y) > 0.75 {
            panel.setFrameOrigin(origin)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

func testGuidePlacement() {
    let visible = CGRect(x: 0, y: 0, width: 1920, height: 1050)
    let window = CGRect(x: 782, y: 325, width: 723, height: 561)
    let guide = CGSize(width: 366, height: 104)
    let origin = GuidePlacement.origin(window: window, guide: guide, within: visible)!
    precondition(window.contains(CGRect(origin: origin, size: guide)))
    precondition(origin.x + guide.width + GuidePlacement.margin == window.maxX)
    precondition(origin.y == window.minY + GuidePlacement.margin)

    let moved = GuidePlacement.origin(window: window.offsetBy(dx: 60, dy: 25), guide: guide, within: visible)
    precondition(moved == CGPoint(x: origin.x + 60, y: origin.y + 25))

    let lower = CGRect(x: 342, y: -745, width: 1147, height: 721)
    let atEdge = CGRect(x: 992, y: -765, width: 520, height: 550)
    let clipped = GuidePlacement.origin(window: atEdge, guide: guide, within: lower)!
    precondition(atEdge.intersection(lower).contains(CGRect(origin: clipped, size: guide)))
    precondition(GuidePlacement.origin(window: window.offsetBy(dx: 1000, dy: 0), guide: guide, within: visible) == nil)
    print("PASS: guide stays inside Settings at the lower right, including on a clipped screen.")
}
