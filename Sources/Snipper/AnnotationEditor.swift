import AppKit
import CoreImage

/// A lightweight markup editor for a freshly-captured snip. Opened from the
/// pencil button on the corner thumbnail. Lets you draw rectangles, ellipses,
/// freehand strokes and arrows over the image, then copies the annotated result
/// to the clipboard (and overwrites the saved PNG when the snip lives in a file).
///
/// Annotations are kept as a list of vector shapes drawn on top of the base
/// image — never painted into the pixels — so undo is trivial and every stroke
/// stays crisp. The flattened export is rendered at the image's true pixel
/// resolution so an annotated Retina snip is exactly as sharp as the original.
final class AnnotationEditorWindowController: NSObject, NSWindowDelegate {
    enum Tool: Int { case rectangle = 0, ellipse, freehand, arrow, text, blur, step, crop }

    /// One drawn shape. For rectangle/ellipse/arrow/blur `points` is
    /// [start, end]; for freehand it's every sampled point along the drag; for
    /// step it's the single badge position. Step badges carry no number — it's
    /// derived from draw order, so undo renumbers the rest automatically.
    struct Annotation {
        var tool: Tool
        var points: [CGPoint]
        var color: NSColor
        var lineWidth: CGFloat
        var text = ""
    }

    /// Called once the editor window has closed, so the owner can drop its
    /// reference and let the controller deallocate.
    var onClose: (() -> Void)?

    private let baseImage: NSImage
    private let pixelSize: NSSize
    private let fileURL: URL
    private let isTemporary: Bool

    private(set) var window: NSWindow!
    private(set) var canvas: AnnotationCanvasView!

    /// Set once the markup was copied or saved, so closing needs no question.
    private var isFinished = false

    private let toolbarHeight: CGFloat = 48

    /// - Parameters:
    ///   - url: the snip on disk (a saved PNG, or a throwaway temp for
    ///     clipboard-only captures). The image is loaded fresh from here so the
    ///     export can match its real pixel dimensions.
    ///   - isTemporary: true when `url` is a temp file the editor now owns and
    ///     must delete on close.
    init?(url: URL, isTemporary: Bool) {
        guard let image = NSImage(contentsOf: url) else { return nil }
        self.baseImage = image
        self.fileURL = url
        self.isTemporary = isTemporary
        self.pixelSize = Self.pixelSize(of: image)
        super.init()
        buildWindow()
    }

    // MARK: - Presentation

    /// Show the editor and take focus. Snipper normally runs as a menu-bar agent
    /// (`.accessory`) and can't become key; the owner flips the app to `.regular`
    /// while any editor is open (and back once the last one closes) so the
    /// controls and ⌘-keys work — see `AppDelegate.openEditor`.
    func present() {
        window.makeKeyAndOrderFront(nil)
        window.center()
        window.makeFirstResponder(canvas)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard !isFinished, !canvas.annotations.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard your markup?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard Markup").hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            self?.isFinished = true
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if isTemporary { try? FileManager.default.removeItem(at: fileURL) }
        onClose?()
    }

    // MARK: - Window / UI construction

    private func buildWindow() {
        let display = displaySize()
        // The toolbar sets the smallest window: a tiny snip used to cut it off.
        let toolbar = buildToolbar()
        let contentSize = NSSize(width: max(display.width, toolbar.fittingSize.width),
                                 height: max(display.height, 160) + toolbarHeight)

        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Edit Snip"
        window.isReleasedWhenClosed = false
        window.delegate = self

        let content = FilledView(.underPageBackgroundColor)
        content.frame = NSRect(origin: .zero, size: contentSize)

        canvas = AnnotationCanvasView(frame: NSRect(x: ((contentSize.width - display.width) / 2).rounded(),
                                                    y: ((contentSize.height - toolbarHeight - display.height) / 2).rounded(),
                                                    width: display.width, height: display.height))
        canvas.configure(image: baseImage, color: .systemRed, lineWidth: 4, tool: .rectangle)
        canvas.onCancel = { [weak self] in self?.window.performClose(nil) }
        content.addSubview(canvas)

        toolbar.frame = NSRect(x: 0, y: contentSize.height - toolbarHeight, width: contentSize.width, height: toolbarHeight)
        content.addSubview(toolbar)
        window.contentView = content
    }

    private func buildToolbar() -> NSView {
        let bar = FilledView(.windowBackgroundColor)

        let tools = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: self,
                                       action: #selector(toolChanged(_:)))
        tools.segmentCount = 8
        let symbols = ["rectangle", "circle", "scribble", "arrow.up.right", "textformat",
                       "circle.grid.3x3.fill", "1.circle", "crop"]
        let names = ["Rectangle", "Ellipse", "Freehand", "Arrow", "Text", "Blur", "Numbered Step", "Crop"]
        for (i, sym) in symbols.enumerated() {
            tools.setImage(NSImage(systemSymbolName: sym, accessibilityDescription: names[i]), forSegment: i)
            tools.setWidth(36, forSegment: i)
            tools.setToolTip(names[i], forSegment: i)
        }
        tools.selectedSegment = 0
        tools.sizeToFit()

        let colorWell = NSColorWell()
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))

        let widthSlider = NSSlider(value: 4, minValue: 1, maxValue: 24, target: self,
                                   action: #selector(widthChanged(_:)))
        widthSlider.isContinuous = true
        widthSlider.toolTip = "Line and text size"

        let undo = toolButton("arrow.uturn.backward", "Undo", #selector(undoTapped))
        undo.keyEquivalent = "z"
        undo.keyEquivalentModifierMask = .command
        undo.toolTip = "Undo (⌘Z)"

        let redo = toolButton("arrow.uturn.forward", "Redo", #selector(redoTapped))
        redo.keyEquivalent = "Z" // capital Z carries the shift
        redo.keyEquivalentModifierMask = [.command, .shift]
        redo.toolTip = "Redo (⇧⌘Z)"

        // OCR: extract the snip's text (error dialogs, logs) to the clipboard —
        // pasting text into an AI prompt beats pasting pixels.
        let ocr = toolButton("text.viewfinder", "Copy Text (OCR)", #selector(ocrTapped))
        ocr.toolTip = "Copy text (OCR)"

        let copy = NSButton(title: "Copy", target: self, action: #selector(copyTapped))
        copy.bezelStyle = .rounded
        copy.keyEquivalent = "\r" // default button — Return copies
        copy.sizeToFit()

        // Soaks up spare width, keeping drawing tools left and results right.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true

        let stack = NSStackView(views: [tools, colorWell, widthSlider, undo, redo, spacer, ocr])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false

        // "Save" and "Copy Path" only make sense when the snip is backed by a
        // real file (a temp's path dies with the editor).
        if !isTemporary {
            let path = toolButton("folder", "Copy Path", #selector(copyPathTapped))
            path.toolTip = "Copy file path"
            stack.addArrangedSubview(path)

            let save = NSButton(title: "Save", target: self, action: #selector(saveTapped))
            save.bezelStyle = .rounded
            save.sizeToFit()
            stack.addArrangedSubview(save)
        }
        stack.addArrangedSubview(copy)

        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            colorWell.widthAnchor.constraint(equalToConstant: 38),
            colorWell.heightAnchor.constraint(equalToConstant: 24),
            widthSlider.widthAnchor.constraint(equalToConstant: 90),
        ])
        return bar
    }

    private func toolButton(_ symbol: String, _ desc: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: desc)!,
                         target: self, action: action)
        b.isBordered = false
        b.contentTintColor = .labelColor
        b.sizeToFit()
        return b
    }

    // MARK: - Toolbar actions

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        canvas.commitText()
        canvas.tool = Tool(rawValue: sender.selectedSegment) ?? .rectangle
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        canvas.strokeColor = sender.color
    }

    @objc private func widthChanged(_ sender: NSSlider) {
        canvas.lineWidth = CGFloat(sender.doubleValue)
    }

    @objc private func undoTapped() { canvas.undo() }

    @objc private func redoTapped() { canvas.redo() }

    @objc private func copyPathTapped() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(fileURL.path, forType: .string)
        flashTitle("Path copied")
    }

    /// Recognize the snip's text off the main thread and put it on the
    /// clipboard. The window stays open — OCR is usually a side-grab on the way
    /// to annotating.
    @objc private func ocrTapped() {
        flashTitle("Reading text…", revertAfter: 0)
        TextRecognizer.recognize(baseImage) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let text):
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                self.flashTitle("Text copied")
            case .failure(.noText):
                self.flashTitle("No text found")
            case .failure:
                self.flashTitle("OCR failed")
            }
        }
    }

    /// Briefly swap the window title as lightweight feedback, then restore it.
    /// `revertAfter: 0` leaves the message up until the next flash.
    private func flashTitle(_ message: String, revertAfter seconds: TimeInterval = 1.6) {
        window.title = message
        guard seconds > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.window.title == message else { return }
            self.window.title = "Edit Snip"
        }
    }

    @objc private func copyTapped() {
        canvas.commitText()
        guard let rep = renderRep() else { NSSound.beep(); return }
        Clipboard.copy(image: flattened(from: rep),
                       pngData: rep.representation(using: .png, properties: [:]))
        isFinished = true
        window.performClose(nil)
    }

    @objc private func saveTapped() {
        canvas.commitText()
        // Nothing drawn → don't rewrite the file. Re-encoding a PNG over itself
        // gains nothing and only risks the original.
        guard !canvas.annotations.isEmpty else {
            if let data = try? Data(contentsOf: fileURL) {
                Clipboard.copy(image: baseImage, pngData: data)
            }
            window.performClose(nil)
            return
        }

        guard let rep = renderRep(),
              let png = rep.representation(using: .png, properties: [:]) else {
            NSSound.beep(); return
        }
        do {
            try png.write(to: fileURL)
        } catch {
            NSLog("Snipper: failed to save annotated snip: \(error)")
            NSSound.beep(); return
        }
        // Keep the app's clipboard-first habit: a saved annotation is also copied.
        Clipboard.copy(image: flattened(from: rep), pngData: png)
        isFinished = true
        window.performClose(nil)
    }

    // MARK: - Flatten / export

    /// Render base image + annotations into a bitmap at full pixel resolution.
    func renderRep() -> NSBitmapImageRep? {
        guard let base = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pixelSize.width),
            pixelsHigh: Int(pixelSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        // Render in the snip's own color space. `screencapture` writes Display
        // P3 on a wide-gamut Mac; flattening through deviceRGB pulled saturated
        // colors toward sRGB, so saving an annotated UI screenshot quietly
        // changed the very colors it was taken to document.
        let rep = sourceColorSpace.flatMap { base.retagging(with: $0) } ?? base
        // 1 point == 1 pixel so the exported PNG carries no surprise DPI scaling.
        rep.size = pixelSize

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx

        let fullRect = NSRect(origin: .zero, size: pixelSize)
        baseImage.draw(in: fullRect)

        // Shapes are stored in canvas-point space; scale them up to pixels.
        let scale = pixelSize.width / canvas.bounds.width
        canvas.drawAnnotations(canvas.annotations, scale: scale)

        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return cropped(rep, scale: scale)
    }

    /// Cut the export down to the last crop drawn, on whole pixels.
    private func cropped(_ rep: NSBitmapImageRep, scale: CGFloat) -> NSBitmapImageRep? {
        guard let crop = canvas.cropRect else { return rep }
        let full = CGRect(origin: .zero, size: pixelSize)
        // The canvas counts from the bottom, bitmaps from the top.
        let pixels = CGRect(x: crop.minX * scale, y: pixelSize.height - crop.maxY * scale,
                            width: crop.width * scale, height: crop.height * scale)
            .integral.intersection(full)
        guard !pixels.isEmpty, let image = rep.cgImage?.cropping(to: pixels) else { return rep }
        return NSBitmapImageRep(cgImage: image)
    }

    private func flattened(from rep: NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: - Geometry

    /// Fit the image into ~90% of the active screen; cap upscaling of small
    /// snips at 2× so a tiny UI grab is still comfortable to draw on.
    private func displaySize() -> NSSize {
        let visible = (NSScreen.main?.visibleFrame.size) ?? NSSize(width: 1440, height: 900)
        let maxW = visible.width * 0.9
        let maxH = visible.height * 0.9 - toolbarHeight
        let scale = min(maxW / pixelSize.width, maxH / pixelSize.height, 2)
        return NSSize(width: max(1, (pixelSize.width * scale).rounded()),
                      height: max(1, (pixelSize.height * scale).rounded()))
    }

    /// True pixel dimensions of the snip — read from the bitmap rep, since
    /// `NSImage.size` is in DPI-dependent points and would lie for Retina grabs.
    private static func pixelSize(of image: NSImage) -> NSSize {
        let reps = image.representations
        if let best = reps.max(by: { $0.pixelsWide < $1.pixelsWide }), best.pixelsWide > 0 {
            return NSSize(width: best.pixelsWide, height: best.pixelsHigh)
        }
        return image.size
    }

    /// Color space of the snip as captured, read off its widest bitmap rep.
    private var sourceColorSpace: NSColorSpace? {
        baseImage.representations
            .compactMap { $0 as? NSBitmapImageRep }
            .max(by: { $0.pixelsWide < $1.pixelsWide })?
            .colorSpace
    }
}

/// The drawing surface: paints the base image plus the live annotation list and
/// turns mouse drags into shapes. Coordinates are kept in the view's own point
/// space; the controller scales them to pixels at export time.
final class AnnotationCanvasView: NSView {
    typealias Tool = AnnotationEditorWindowController.Tool
    typealias Annotation = AnnotationEditorWindowController.Annotation

    private(set) var annotations: [Annotation] = []
    private var textField: NSTextField?
    private var current: Annotation?
    /// Undone shapes, newest last. Cleared as soon as a new shape is drawn —
    /// the usual "you branched, the redo tail is gone" rule.
    private var undone: [Annotation] = []

    var tool: Tool = .rectangle
    var strokeColor: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var onCancel: (() -> Void)?

    private var image: NSImage?

    // Pixelated copy of the base image, built once on first use of the blur
    // tool. Blur regions just draw the matching crop of this image, so the
    // effect is identical on screen and in the export.
    private var pixelatedImage: NSImage?
    private var pixelatedSize: NSSize = .zero

    func configure(image: NSImage, color: NSColor, lineWidth: CGFloat, tool: Tool) {
        self.image = image
        self.strokeColor = color
        self.lineWidth = lineWidth
        self.tool = tool
        needsDisplay = true
    }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        image?.draw(in: bounds)
        var live = annotations
        if let current { live.append(current) }
        drawAnnotations(live, scale: 1)

        // Dim what the crop leaves out.
        if let crop = live.last(where: { $0.tool == .crop }) {
            let outside = NSBezierPath(rect: bounds)
            outside.append(NSBezierPath(rect: rect(crop.points[0], crop.points[1])))
            outside.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.55).setFill()
            outside.fill()
        }
    }

    /// The part to keep, in canvas points. The newest crop wins; undo restores the last.
    var cropRect: CGRect? {
        annotations.last { $0.tool == .crop }.map { rect($0.points[0], $0.points[1]) }
    }

    /// Stroke every annotation. `scale` maps stored point coords to the target
    /// space (1 on screen, pixels/points on export).
    func drawAnnotations(_ list: [Annotation], scale: CGFloat) {
        var stepNumber = 0
        for ann in list {
            switch ann.tool {
            case .blur:
                drawBlur(ann, scale: scale)
            case .crop:
                break
            case .text:
                drawText(ann, scale: scale)
            case .step:
                stepNumber += 1
                drawStep(ann, number: stepNumber, scale: scale)
            default:
                ann.color.setStroke()
                let path = bezierPath(for: ann, scale: scale)
                path.lineWidth = max(0.5, ann.lineWidth * scale)
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
        }
    }

    /// Paint the matching crop of the pixelated image over the dragged rect.
    private func drawBlur(_ ann: Annotation, scale: CGFloat) {
        guard ann.points.count >= 2, let pixelated = pixelatedOrBuild() else { return }
        let a = CGPoint(x: ann.points[0].x * scale, y: ann.points[0].y * scale)
        let b = CGPoint(x: ann.points[1].x * scale, y: ann.points[1].y * scale)
        let dest = rect(a, b)
        // Map the annotation rect (canvas points) into the pixelated image's
        // own coordinate space (1 point == 1 source pixel).
        let toSource = pixelatedSize.width / bounds.width
        let src = NSRect(x: min(ann.points[0].x, ann.points[1].x) * toSource,
                         y: min(ann.points[0].y, ann.points[1].y) * toSource,
                         width: abs(ann.points[0].x - ann.points[1].x) * toSource,
                         height: abs(ann.points[0].y - ann.points[1].y) * toSource)
        pixelated.draw(in: dest, from: src, operation: .sourceOver, fraction: 1,
                       respectFlipped: false,
                       hints: [.interpolation: NSImageInterpolation.none.rawValue])
    }

    private static func font(for lineWidth: CGFloat, scale: CGFloat) -> NSFont {
        .systemFont(ofSize: (10 + lineWidth * 2.5) * scale, weight: .semibold)
    }

    /// Text with a white edge, so it reads on any screenshot. `points[0]` is its top left.
    private func drawText(_ ann: Annotation, scale: CGFloat) {
        let font = Self.font(for: ann.lineWidth, scale: scale)
        let text = ann.text as NSString
        let size = text.size(withAttributes: [.font: font])
        let origin = CGPoint(x: ann.points[0].x * scale, y: ann.points[0].y * scale - size.height)
        text.draw(at: origin, withAttributes: [.font: font, .strokeColor: NSColor.white, .strokeWidth: 22])
        text.draw(at: origin, withAttributes: [.font: font, .foregroundColor: ann.color])
    }

    /// A filled circle badge with the step's number centered in white.
    private func drawStep(_ ann: Annotation, number: Int, scale: CGFloat) {
        guard let p = ann.points.first else { return }
        let center = CGPoint(x: p.x * scale, y: p.y * scale)
        let radius = max(14, ann.lineWidth * 3.5) * scale
        let circleRect = NSRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2)
        let circle = NSBezierPath(ovalIn: circleRect)
        ann.color.setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = max(1, 2 * scale)
        circle.stroke()

        let text = "\(number)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: radius * 1.05),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: center.x - size.width / 2,
                              y: center.y - size.height / 2),
                  withAttributes: attrs)
    }

    /// Build the pixelated copy lazily — most edits never touch the blur tool.
    private func pixelatedOrBuild() -> NSImage? {
        if let pixelatedImage { return pixelatedImage }
        guard let image,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let filter = CIFilter(name: "CIPixellate") else { return nil }
        let input = CIImage(cgImage: cg)
        filter.setValue(input, forKey: kCIInputImageKey)
        // Block size tracks image width so the mosaic reads the same on a tiny
        // UI grab and a full-screen Retina capture.
        filter.setValue(max(8, CGFloat(cg.width) / 80), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage,
              let outCG = CIContext().createCGImage(output, from: input.extent) else { return nil }
        pixelatedSize = NSSize(width: cg.width, height: cg.height)
        let result = NSImage(cgImage: outCG, size: pixelatedSize)
        pixelatedImage = result
        return result
    }

    private func bezierPath(for ann: Annotation, scale: CGFloat) -> NSBezierPath {
        let pts = ann.points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
        let path = NSBezierPath()
        switch ann.tool {
        case .rectangle:
            guard pts.count >= 2 else { break }
            path.appendRect(rect(pts[0], pts[1]))
        case .ellipse:
            guard pts.count >= 2 else { break }
            path.appendOval(in: rect(pts[0], pts[1]))
        case .freehand:
            guard let first = pts.first else { break }
            path.move(to: first)
            for p in pts.dropFirst() { path.line(to: p) }
        case .arrow:
            guard pts.count >= 2 else { break }
            appendArrow(to: path, from: pts[0], to: pts[1], lineWidth: ann.lineWidth * scale)
        case .blur, .step, .text, .crop:
            break // drawn directly in drawAnnotations, never stroked as a path
        }
        return path
    }

    private func rect(_ a: CGPoint, _ b: CGPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private func appendArrow(to path: NSBezierPath, from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) {
        path.move(to: start)
        path.line(to: end)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = max(12, lineWidth * 3.5)
        let headAngle = CGFloat.pi / 6 // 30°
        let left = CGPoint(x: end.x - headLength * cos(angle - headAngle),
                           y: end.y - headLength * sin(angle - headAngle))
        let right = CGPoint(x: end.x - headLength * cos(angle + headAngle),
                            y: end.y - headLength * sin(angle + headAngle))
        path.move(to: end); path.line(to: left)
        path.move(to: end); path.line(to: right)
    }

    // MARK: - Mouse → shapes

    override func mouseDown(with event: NSEvent) {
        let p = clamp(convert(event.locationInWindow, from: nil))
        if textField != nil {
            commitText()
            return
        }
        if tool == .text {
            beginText(at: p)
            return
        }
        current = Annotation(tool: tool, points: [p, p], color: strokeColor, lineWidth: lineWidth)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard current != nil else { return }
        let p = clamp(convert(event.locationInWindow, from: nil))
        switch current!.tool {
        case .freehand:
            current!.points.append(p)
        case .step:
            current!.points[0] = p // dragging fine-positions the badge
        default:
            current!.points[1] = p
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let shape = current else { return }
        current = nil
        if isMeaningful(shape) { add(shape) }
        needsDisplay = true
    }

    func add(_ shape: Annotation) {
        annotations.append(shape)
        undone.removeAll()
        needsDisplay = true
    }

    // MARK: - Text

    private func beginText(at point: CGPoint) {
        let font = Self.font(for: lineWidth, scale: 1)
        let height = ceil(font.ascender - font.descender + font.leading) + 2
        // Keep the line inside the picture when clicked near an edge.
        let x = min(point.x, max(0, bounds.width - 60))
        let y = min(max(point.y - height / 2, 0), max(0, bounds.height - height))
        let field = NSTextField(frame: NSRect(x: x, y: y, width: max(60, bounds.width - x), height: height))
        field.font = font
        field.textColor = strokeColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Type, then press Return"
        field.cell?.isScrollable = true
        field.delegate = self
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    /// Turn the text being typed into a shape. Safe to call when there's none.
    func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard !text.isEmpty else { return }
        // Text fields inset their text by 2 points.
        add(Annotation(tool: .text, points: [CGPoint(x: field.frame.minX + 2, y: field.frame.maxY)],
                       color: field.textColor ?? strokeColor, lineWidth: lineWidth, text: text))
    }

    /// Drop accidental dot-clicks: a shape that never really moved.
    private func isMeaningful(_ ann: Annotation) -> Bool {
        if ann.tool == .step { return true } // a step IS a click
        if ann.tool == .freehand { return ann.points.count > 1 }
        guard ann.points.count >= 2 else { return false }
        return hypot(ann.points[0].x - ann.points[1].x, ann.points[0].y - ann.points[1].y) > 3
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    // MARK: - Editing

    func undo() {
        guard let last = annotations.popLast() else { return }
        undone.append(last)
        needsDisplay = true
    }

    func redo() {
        guard let next = undone.popLast() else { return }
        annotations.append(next)
        needsDisplay = true
    }

    /// Esc cancels the shape being drawn. It deliberately does *not* close the
    /// window while finished work is on the canvas — losing a dozen annotations
    /// to a stray keypress isn't a fair trade for a shortcut.
    override func cancelOperation(_ sender: Any?) {
        if current != nil {
            current = nil
            needsDisplay = true
            return
        }
        guard annotations.isEmpty else { NSSound.beep(); return }
        onCancel?()
    }
}

extension AnnotationCanvasView: NSTextFieldDelegate {
    /// Return keeps the text and Esc drops it. Handled here so Return doesn't
    /// also press the window's default button.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitText()
        case #selector(NSResponder.cancelOperation(_:)):
            (control as? NSTextField)?.stringValue = ""
            commitText()
        default:
            return false
        }
        return true
    }
}
