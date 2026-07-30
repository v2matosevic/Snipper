import AppKit
import Vision

/// On-device text recognition (Apple's Vision framework), shared by the ⇧⌥T
/// text grab and the markup editor's Copy Text button. Nothing leaves the Mac.
enum TextRecognizer {
    enum Failure: Error {
        case noImage
        case noText
        case failed(Error)
    }

    /// Recognize text off the main thread. `completion` runs on the main queue
    /// with the recognized lines joined by newlines, top to bottom.
    static func recognize(_ image: NSImage,
                          completion: @escaping (Result<String, Failure>) -> Void) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(.failure(.noImage))
            return
        }

        let request = VNRecognizeTextRequest { request, _ in
            let lines = (request.results as? [VNRecognizedTextObservation] ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
            DispatchQueue.main.async {
                completion(lines.isEmpty ? .failure(.noText)
                                         : .success(lines.joined(separator: "\n")))
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try VNImageRequestHandler(cgImage: cg).perform([request])
            } catch {
                // The request's own handler never ran, so this is the only reply.
                DispatchQueue.main.async { completion(.failure(.failed(error))) }
            }
        }
    }
}

/// Putting a capture on the clipboard the way receivers actually want it.
enum Clipboard {
    /// Write PNG first, TIFF second.
    ///
    /// `writeObjects([NSImage])` declares TIFF *only* — uncompressed, ~24 MB for
    /// a Retina window grab whose PNG is 3 MB. Browsers, chat inputs and design
    /// tools all prefer PNG, so leading with it makes every paste smaller and
    /// faster; TIFF stays on as a fallback for older receivers.
    static func copy(image: NSImage, pngData: Data?) {
        let item = NSPasteboardItem()
        if let pngData {
            item.setData(pngData, forType: .png)
        }
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}
