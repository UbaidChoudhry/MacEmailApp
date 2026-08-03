import AppKit
import SwiftUI

/// An AppKit-backed list row that separates a normal click from a drag.
/// SwiftUI's `onDrag` can claim the initial mouse-down in a List row. Here a
/// click selects immediately, and an in-progress click becomes a drag only
/// after the pointer crosses the system-standard small movement threshold.
struct ClickAndDragRow<Content: View>: NSViewRepresentable {
    let threadKey: String
    let onClick: () -> Void
    let content: Content

    init(threadKey: String, onClick: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.threadKey = threadKey
        self.onClick = onClick
        self.content = content()
    }

    func makeNSView(context: Context) -> ClickAndDragContainer<Content> {
        ClickAndDragContainer(rootView: content, threadKey: threadKey, onClick: onClick)
    }

    func updateNSView(_ nsView: ClickAndDragContainer<Content>, context: Context) {
        nsView.hostingView.rootView = content
        nsView.threadKey = threadKey
        nsView.onClick = onClick
    }
}

@MainActor
private protocol RowMouseHandling: AnyObject {
    func handleMouseDown(_ event: NSEvent)
}

@MainActor
final class ClickAndDragContainer<Content: View>: NSView, NSDraggingSource, RowMouseHandling {
    let hostingView: MouseForwardingHostingView<Content>
    var threadKey: String
    var onClick: () -> Void

    init(rootView: Content, threadKey: String, onClick: @escaping () -> Void) {
        self.threadKey = threadKey
        self.onClick = onClick
        hostingView = MouseForwardingHostingView(rootView: rootView)
        super.init(frame: .zero)

        hostingView.mouseHandler = self
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func handleMouseDown(_ event: NSEvent) {
        onClick()
        guard let window else { return }

        let start = event.locationInWindow
        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: .infinity,
            mode: .eventTracking
        ) { [weak self] nextEvent, stop in
            guard let self else {
                stop.pointee = true
                return
            }
            guard let nextEvent else {
                stop.pointee = true
                return
            }

            if nextEvent.type == .leftMouseUp {
                stop.pointee = true
                return
            }

            let location = nextEvent.locationInWindow
            let distance = hypot(location.x - start.x, location.y - start.y)
            guard distance >= 4 else { return }

            self.beginDrag(using: nextEvent)
            stop.pointee = true
        }
    }

    private func beginDrag(using event: NSEvent) {
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(threadKey, forType: .string)

        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let image = dragPreviewImage()
        let mouseLocation = convert(event.locationInWindow, from: nil)
        // Keep the dragging item anchored to the source row. AppKit preserves
        // the mouse position within that frame as it moves; the image component
        // is therefore a stable, cursor-relative offset with no screen-space
        // coordinate conversion or fly-in animation.
        draggingItem.draggingFrame = bounds
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = image
        component.frame = dragPreviewFrame(at: mouseLocation, imageSize: image.size)
        draggingItem.imageComponentsProvider = { [component] in [component] }
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    /// Option A: near bottom-right of the pointer hotspot, with clear space
    /// around the whole arrow—not merely its click point.
    private func dragPreviewFrame(at pointer: NSPoint, imageSize: NSSize) -> NSRect {
        NSRect(
            x: pointer.x + 25,
            y: pointer.y - imageSize.height - 32,
            width: imageSize.width,
            height: imageSize.height
        )
    }

    /// Option A: a high-contrast blue tile with a white envelope, used only as
    /// the image that follows the cursor during a drag.
    private func dragPreviewImage() -> NSImage {
        let size = NSSize(width: 42, height: 34)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }

        let tile = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: tile, xRadius: 8, yRadius: 8).fill()

        NSColor.white.setStroke()
        let border = NSBezierPath(roundedRect: tile, xRadius: 8, yRadius: 8)
        border.lineWidth = 2
        border.stroke()

        let envelope = NSRect(x: 10, y: 9, width: 22, height: 16)
        let outline = NSBezierPath(roundedRect: envelope, xRadius: 2, yRadius: 2)
        outline.lineWidth = 1.8
        outline.stroke()

        let flap = NSBezierPath()
        flap.move(to: NSPoint(x: envelope.minX + 1.5, y: envelope.maxY - 1.5))
        flap.line(to: NSPoint(x: envelope.midX, y: envelope.midY - 1))
        flap.line(to: NSPoint(x: envelope.maxX - 1.5, y: envelope.maxY - 1.5))
        flap.lineWidth = 1.8
        flap.lineJoinStyle = .round
        flap.stroke()
        return image
    }

    nonisolated func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

}

@MainActor
final class MouseForwardingHostingView<Content: View>: NSHostingView<Content> {
    fileprivate weak var mouseHandler: (any RowMouseHandling)?

    override func mouseDown(with event: NSEvent) {
        mouseHandler?.handleMouseDown(event)
    }
}
