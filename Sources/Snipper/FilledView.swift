import AppKit

/// A plain background that follows light and dark mode. A layer's color is
/// fixed when it's set, so it stayed white after switching to dark.
final class FilledView: NSView {
    private let color: NSColor

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        // Not `dirtyRect`: macOS may pass one larger than the view.
        color.setFill()
        bounds.fill()
    }
}
