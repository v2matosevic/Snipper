import Foundation

/// Shared naming and save logic for both stills and recordings.
///
/// Captures are named `Snip <timestamp>.png` / `Recording <timestamp>.mov`, and
/// `RetentionService` sweeps on exactly those prefixes — so the uniquing suffix
/// added on a same-second collision stays inside the naming scheme.
enum CaptureFile {
    /// Fixed format, fixed locale: a system set to a non-Gregorian calendar
    /// would otherwise render `yyyy` as e.g. 2569 and write filenames that
    /// don't sort or read like the rest.
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()

    /// Whether a file is one of ours. Retention and the history both go by this.
    static func isCapture(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return (name.hasPrefix("Snip ") && url.pathExtension == "png")
            || (name.hasPrefix("Recording ") && url.pathExtension == "mov")
    }

    /// When a capture was taken, from its name.
    static func date(of url: URL) -> Date? {
        let name = url.deletingPathExtension().lastPathComponent
        guard let space = name.firstIndex(of: " ") else { return nil }
        return stamp.date(from: String(name[name.index(after: space)...].prefix(22)))
    }

    /// Move `tempURL` into `directory` under a fresh, non-colliding name.
    ///
    /// Returns nil when the capture could not be saved — never an existing
    /// file's URL. The old version returned the *pre-existing* file on a
    /// collision after deleting the new temp, so a second snip in the same
    /// second lost its bytes and opened the first snip instead.
    static func persist(_ tempURL: URL, into directory: URL,
                        prefix: String, ext: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let destURL = availableURL(in: directory, prefix: prefix, ext: ext)
        do {
            try fm.moveItem(at: tempURL, to: destURL)
            return destURL
        } catch {
            // Cross-volume moves fail; fall back to copy — but only report
            // success if the copy itself landed.
            do {
                try fm.copyItem(at: tempURL, to: destURL)
                try? fm.removeItem(at: tempURL)
                return destURL
            } catch {
                NSLog("Snipper: couldn't save capture to \(destURL.path): \(error)")
                return nil
            }
        }
    }

    /// `Snip 2026-07-30 at 13.12.14.png`, or `… (2).png` when that second
    /// already produced a capture.
    private static func availableURL(in directory: URL, prefix: String, ext: String) -> URL {
        let fm = FileManager.default
        let base = "\(prefix) \(stamp.string(from: Date()))"

        let first = directory.appendingPathComponent("\(base).\(ext)")
        guard fm.fileExists(atPath: first.path) else { return first }

        for n in 2...999 {
            let candidate = directory.appendingPathComponent("\(base) (\(n)).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        // 999 captures in one second isn't a real case, but never overwrite.
        return directory.appendingPathComponent("\(base) \(UUID().uuidString).\(ext)")
    }
}
