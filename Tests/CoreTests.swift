import AppKit

/// Checks on real files and the real editor, offscreen. Never touches ~/Pictures.
@main
struct CoreTests {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        print("\(condition ? "PASS" : "FAIL"): \(name)")
        if !condition { failures += 1 }
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snipper-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history(folder)
        editor(folder)
        check(Elapsed.string(7.9) == "0:07" && Elapsed.string(750) == "12:30" && Elapsed.string(3723) == "1:02:03", "Recording time")
        try? FileManager.default.removeItem(at: folder)
        exit(failures == 0 ? 0 : 1)
    }

    static func history(_ folder: URL) {
        for name in ["Snip 2026-12-17 at 14.17.22.png", "Snip 2026-12-17 at 14.17.22 (2).png",
                     "Recording 2026-12-20 at 09.00.00.mov", "Holiday.png", "Snip notes.txt"] {
            try! Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        let store = HistoryStore(directory: folder)
        store.reload()
        check(store.captures.count == 3, "History lists only Snipper's own files")
        check(store.captures.first?.isRecording == true, "Newest first, by the time in the name")
        let parts = Calendar.current.dateComponents([.day, .hour, .minute], from: store.captures[1].created)
        check(parts.day == 17 && parts.hour == 14 && parts.minute == 17, "Capture time comes from the name")
        check(store.days.map(\.captures.count) == [1, 2], "Grouped by day")
        store.filter = .recordings
        check(store.days.flatMap(\.captures).count == 1, "Recordings filter")
        store.filter = .screenshots
        check(store.days.flatMap(\.captures).count == 2, "Screenshots filter")
    }

    /// Four colored quarters: top left red, top right green, bottom left blue, bottom right white.
    @MainActor static func editor(_ folder: URL) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (color, rect) in [(NSColor.red, NSRect(x: 0, y: 100, width: 200, height: 100)), (.green, NSRect(x: 200, y: 100, width: 200, height: 100)),
                              (.blue, NSRect(x: 0, y: 0, width: 200, height: 100)), (.white, NSRect(x: 200, y: 0, width: 200, height: 100))] {
            color.setFill(); rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let url = folder.appendingPathComponent("quarters.png")
        try! rep.representation(using: .png, properties: [:])!.write(to: url)

        let editor = AnnotationEditorWindowController(url: url, isTemporary: false)!
        let canvas = editor.canvas!, size = canvas.bounds.size
        let bar = editor.window.contentView!.subviews.last!
        check(bar.frame.width >= bar.fittingSize.width, "A small snip still shows the whole toolbar")

        let frame = editor.window.contentView!
        let screen = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
        frame.cacheDisplay(in: frame.bounds, to: screen)
        let density = CGFloat(screen.pixelsWide) / frame.bounds.width
        let corner = canvas.convert(CGPoint(x: 20, y: size.height - 20), to: frame)
        let seen = screen.colorAt(x: Int(corner.x * density), y: Int((frame.bounds.height - corner.y) * density))!.usingColorSpace(.deviceRGB)!
        check(seen.redComponent > 0.8 && seen.greenComponent < 0.4, "The picture is visible in the editor")

        func shape(_ tool: AnnotationEditorWindowController.Tool, _ a: CGPoint, _ b: CGPoint, text: String = "") -> AnnotationEditorWindowController.Annotation {
            .init(tool: tool, points: [a, b], color: .black, lineWidth: 4, text: text)
        }
        check(editor.renderRep()?.pixelsWide == 400, "Without a crop the full picture is exported")
        // Drag out the top right quarter.
        canvas.add(shape(.crop, CGPoint(x: size.width / 2, y: size.height / 2), CGPoint(x: size.width, y: size.height)))
        let cropped = editor.renderRep()!
        check(cropped.pixelsWide == 200 && cropped.pixelsHigh == 100, "Crop exports exactly the chosen pixels")
        let color = cropped.colorAt(x: 100, y: 50)!.usingColorSpace(.deviceRGB)!
        check(color.greenComponent > 0.9 && color.redComponent < 0.4, "Crop keeps the right part")
        canvas.undo()
        check(editor.renderRep()?.pixelsWide == 400, "Undo brings the full picture back")

        canvas.add(shape(.text, CGPoint(x: size.width * 0.6, y: size.height * 0.4), .zero, text: "Čaj"))
        let texted = editor.renderRep()!
        var dark = 0
        for x in 200..<400 { for y in 100..<200 where texted.colorAt(x: x, y: y)!.brightnessComponent < 0.3 { dark += 1 } }
        check(dark > 20, "Text lands in the exported picture where it was placed")
    }
}
