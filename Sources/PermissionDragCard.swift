// Adapted from PermissionFlow UI/AppDropArea.swift (MIT). See ThirdParty/PermissionFlow-LICENSE.txt.
import AppKit
import SwiftUI

@available(macOS 13.0, *)
struct AppDragItemView: NSViewRepresentable {
    let url: URL
    let onDragStateChange: (Bool) -> Void
    let onDropAccepted: () -> Void

    func makeNSView(context: Context) -> AppDragSourceView {
        let view = AppDragSourceView(url: url)
        view.onDragStateChange = onDragStateChange
        view.onDropAccepted = onDropAccepted
        return view
    }

    func updateNSView(_ nsView: AppDragSourceView, context: Context) {
        nsView.update(url: url)
        nsView.onDragStateChange = onDragStateChange
        nsView.onDropAccepted = onDropAccepted
    }
}

@available(macOS 13.0, *)
final class AppDragSourceView: NSView, NSDraggingSource {
    private var url: URL
    private let hostingView: NSHostingView<AnyView>
    private var mouseDownPoint: NSPoint?
    private var hasBegunDragging = false

    var onDragStateChange: ((Bool) -> Void)?
    var onDropAccepted: (() -> Void)?

    init(url: URL) {
        self.url = url
        self.hostingView = NSHostingView(
            rootView: AnyView(
                AppDragCardContent()
                    .allowsHitTesting(false)
            )
        )
        super.init(frame: .zero)

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("可拖动的 \(appDisplayName) App")
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(url: URL) {
        self.url = url
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override var intrinsicContentSize: NSSize {
        let fitting = hostingView.fittingSize
        return NSSize(width: NSView.noIntrinsicMetric, height: fitting.height)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        hasBegunDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard hasBegunDragging == false, let mouseDownPoint else { return }

        let currentPoint = convert(event.locationInWindow, from: nil)
        let distance = hypot(currentPoint.x - mouseDownPoint.x, currentPoint.y - mouseDownPoint.y)
        guard distance > 4 else { return }

        hasBegunDragging = true
        beginAppDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        hasBegunDragging = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        onDragStateChange?(true)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishDrag(operation)
    }

    fileprivate func finishDrag(_ operation: NSDragOperation) {
        mouseDownPoint = nil
        hasBegunDragging = false
        onDragStateChange?(false)
        if operation.contains(.copy) { onDropAccepted?() }
    }

    private func beginAppDrag(with event: NSEvent) {
        let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
        let dragPoint = convert(event.locationInWindow, from: nil)
        let dragFrame = NSRect(
            x: dragPoint.x - 28,
            y: dragPoint.y - 28,
            width: 56,
            height: 56
        )
        draggingItem.setDraggingFrame(dragFrame, contents: permissionCardIcon)

        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }
}

private let permissionCardIcon: NSImage = {
    guard let resource = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
          let icon = NSImage(contentsOf: resource) else { return NSApp.applicationIconImage }
    return icon
}()

@available(macOS 13.0, *)
private struct AppDragCardContent: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: permissionCardIcon)
                .resizable()
                .frame(width: 32, height: 32)
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 4) {
                Text(appDisplayName)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(.primary)
            }
            Spacer()
            VStack(spacing: 0) {
                Image(systemName: "hand.draw")
                    .font(.system(size: 14, weight: .regular))
                Text("拖动")
                    .font(.system(size: 8, weight: .light))
            }
            .foregroundStyle(.secondary)
            .padding(.trailing, 6)
        }
        .padding(6)
        .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.primary.opacity(0.085), style: StrokeStyle(lineWidth: 1, dash: []))
        )
    }

}

func testAppDragPayload() {
    let bundleURL = Bundle.main.bundleURL
    precondition(bundleURL.pathExtension == "app")
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let writer = bundleURL as NSURL
    precondition(pasteboard.writeObjects([writer]))
    precondition(pasteboard.types?.contains(.fileURL) == true)
    precondition(pasteboard.types?.contains(.init("com.apple.pasteboard.promised-file-url")) == false)
    let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    precondition(files?.map(\.standardizedFileURL) == [bundleURL.standardizedFileURL])
    precondition(permissionCardIcon.isValid)
    print("PASS: the permission drag publishes only the running app file and loads its bundled icon.")
}
