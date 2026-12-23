import AppKit
import AVFoundation
import QuickLookThumbnailing

/// One saved screenshot or recording.
struct Capture: Identifiable, Equatable {
    let url: URL
    let created: Date
    /// Changes when the file is edited, so its thumbnail is redrawn.
    let modified: Date
    var isRecording: Bool { url.pathExtension.lowercased() == "mov" }
    var id: String { "\(url.path)#\(modified.timeIntervalSinceReferenceDate)" }
}

/// The captures in the save folder, kept current while the history is open.
final class HistoryStore: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", screenshots = "Screenshots", recordings = "Recordings"
        var id: String { rawValue }
    }

    struct Day: Identifiable, Equatable {
        let date: Date
        let captures: [Capture]
        var id: Date { date }
    }

    @Published var filter: Filter = .all
    @Published private(set) var captures: [Capture] = []

    let directory: URL
    private var watcher: DispatchSourceFileSystemObject?

    init(directory: URL) { self.directory = directory }

    var days: [Day] {
        let visible = captures.filter {
            switch filter {
            case .all: return true
            case .screenshots: return !$0.isRecording
            case .recordings: return $0.isRecording
            }
        }
        return Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.created) }
            .map { Day(date: $0.key, captures: $0.value) }
            .sorted { $0.date > $1.date }
    }

    func start() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reload()
        guard watcher == nil else { return }
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.reload() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
    }

    func reload() {
        let fresh = Self.load(directory)
        if fresh != captures { captures = fresh }
    }

    static func load(_ directory: URL) -> [Capture] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return files.filter(CaptureFile.isCapture).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            // An edit replaces the file and its creation date; the name keeps the real one.
            let created = CaptureFile.date(of: url) ?? values.creationDate ?? .distantPast
            return Capture(url: url, created: created, modified: values.contentModificationDate ?? created)
        }
        .sorted { $0.created > $1.created }
    }

    // MARK: - Actions

    func copy(_ capture: Capture) {
        if !capture.isRecording, let data = try? Data(contentsOf: capture.url), let image = NSImage(data: data) {
            Clipboard.copy(image: image, pngData: data)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([capture.url as NSURL])
        }
    }

    func trash(_ capture: Capture) {
        do {
            try FileManager.default.trashItem(at: capture.url, resultingItemURL: nil)
        } catch {
            NSApp.presentError(error)
        }
        reload()
    }

    // MARK: - Thumbnails

    private static let thumbnails = NSCache<NSString, NSImage>()

    static func thumbnail(for capture: Capture, size: CGSize) async -> NSImage? {
        if let hit = thumbnails.object(forKey: capture.id as NSString) { return hit }
        let request = QLThumbnailGenerator.Request(fileAt: capture.url, size: size, scale: 2, representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage else { return nil }
        thumbnails.setObject(image, forKey: capture.id as NSString)
        return image
    }

    static func duration(of capture: Capture) async -> String? {
        guard capture.isRecording,
              let time = try? await AVURLAsset(url: capture.url).load(.duration), time.isNumeric else { return nil }
        return Elapsed.string(time.seconds)
    }
}

enum Elapsed {
    /// "0:07", "12:30", "1:02:03"
    static func string(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
