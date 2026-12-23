import AppKit

/// Drives macOS's native interactive capture (`/usr/sbin/screencapture -i`) and
/// routes the result to the clipboard and/or a save folder.
///
/// Shelling out to the system tool gives us the exact crosshair selection UI of
/// ⌘⇧4 (drag a region, or press Space to grab a window) for free — no custom
/// overlay, no ScreenCaptureKit plumbing.
final class ScreenshotService {
    enum Destination: Int {
        case both = 0          // copy to clipboard AND save a PNG (default)
        case clipboardOnly = 1
        case folderOnly = 2
    }

    /// What a finished capture yields: the image (for the corner preview), the
    /// file to open when the preview is clicked, and whether that file is a
    /// throwaway temp that should be deleted once the preview goes away.
    struct Result {
        let image: NSImage
        let url: URL
        let isTemporary: Bool
    }

    /// Outcome of a ⇧⌥T text grab, for menu-bar feedback.
    enum TextResult {
        case copied(lineCount: Int)
        case noText
        case cancelled
        case failed
    }

    var destination: Destination = .both

    /// Called on the main queue after a successful capture.
    var onCapture: ((Result) -> Void)?

    /// Called when a capture came back empty because macOS blocks screen recording.
    var onPermissionMissing: (() -> Void)?

    /// One interactive capture at a time. A second ⇧⌥S while the crosshair is
    /// already up would otherwise start a competing `screencapture -i`.
    private var isCapturing = false

    /// `~/Pictures/Snipper` — where snips land when the destination includes a folder.
    var saveDirectory: URL {
        let pictures = FileManager.default
            .urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return pictures.appendingPathComponent("Snipper", isDirectory: true)
    }

    /// Launches the native region selector. Returns immediately; the result is
    /// handled asynchronously once the user finishes (or cancels) the selection.
    func captureInteractive() {
        runInteractiveCapture { [weak self] tempURL in
            guard let self, let tempURL else { return }
            self.handleResult(tempURL: tempURL)
        }
    }

    /// ⇧⌥T: grab a region, read its text on-device, and leave the *text* on the
    /// clipboard. Pasting an error message into an AI prompt beats pasting a
    /// picture of one. The capture itself is a throwaway — nothing is saved.
    func captureText(completion: @escaping (TextResult) -> Void) {
        runInteractiveCapture { tempURL in
            guard let tempURL else { completion(.cancelled); return }
            // Read the bytes up front so the temp can go away immediately;
            // NSImage would otherwise keep the file on the hook.
            let data = try? Data(contentsOf: tempURL)
            try? FileManager.default.removeItem(at: tempURL)

            guard let data, let image = NSImage(data: data) else {
                completion(.failed)
                return
            }
            TextRecognizer.recognize(image) { result in
                switch result {
                case .success(let text):
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                    completion(.copied(lineCount: text.split(separator: "\n").count))
                case .failure(.noText):
                    completion(.noText)
                case .failure:
                    completion(.failed)
                }
            }
        }
    }

    // MARK: - Capture

    /// Run the crosshair once and hand back the captured temp file, or nil if
    /// the user cancelled (Esc writes no file) or the tool failed to launch.
    private func runInteractiveCapture(_ completion: @escaping (URL?) -> Void) {
        guard !isCapturing else { return }
        isCapturing = true

        // Always capture to a temp file first so we can reliably do BOTH
        // clipboard and folder (and show a preview) from one shot.
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("snip-\(UUID().uuidString).png")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i : interactive selection (drag a region, Space toggles window mode)
        // -o : omit the window shadow when capturing a window
        // -x : silent — no camera shutter sound
        task.arguments = ["-i", "-o", "-x", tempURL.path]

        task.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.isCapturing = false
                let written = FileManager.default.fileExists(atPath: tempURL.path)
                // Without the permission every capture fails exactly like a cancel.
                if !written, !CGPreflightScreenCaptureAccess() { self?.onPermissionMissing?() }
                completion(written ? tempURL : nil)
            }
        }

        do {
            try task.run()
        } catch {
            NSLog("Snipper: failed to launch screencapture: \(error)")
            isCapturing = false
            completion(nil)
        }
    }

    // MARK: - Result handling

    private func handleResult(tempURL: URL) {
        // Read the encoded PNG once: it feeds both the preview image and the
        // clipboard, and has to be read before persist() moves the file.
        guard let data = try? Data(contentsOf: tempURL),
              let image = NSImage(data: data) else { return }

        if destination != .folderOnly {
            Clipboard.copy(image: image, pngData: data)
        }

        let result: Result
        switch destination {
        case .both, .folderOnly:
            let saved = CaptureFile.persist(tempURL, into: saveDirectory,
                                            prefix: "Snip", ext: "png") ?? tempURL
            result = Result(image: image, url: saved, isTemporary: saved == tempURL)
        case .clipboardOnly:
            // Keep the temp file so the corner preview can open it; it's cleaned
            // up when the preview is dismissed.
            result = Result(image: image, url: tempURL, isTemporary: true)
        }

        onCapture?(result)
    }
}
