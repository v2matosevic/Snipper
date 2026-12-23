import AppKit
import SwiftUI

/// Every screenshot and recording still on this Mac, newest first.
final class HistoryWindowController: NSObject, EditorWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    private let store: HistoryStore
    private let window: NSWindow

    init(store: HistoryStore, retentionDays: Int, onOpen: @escaping (URL) -> Void, onCapture: @escaping () -> Void) {
        self.store = store
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "History"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 440, height: 320)
        window.contentView = NSHostingView(rootView: HistoryView(
            store: store, retentionDays: retentionDays, onOpen: onOpen, onCapture: onCapture))
        window.center()
        window.setFrameAutosaveName("History")
        window.delegate = self
    }

    func present() {
        store.start()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        store.stop()
        onClose?()
    }
}

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    let retentionDays: Int
    let onOpen: (URL) -> Void
    let onCapture: () -> Void

    var body: some View {
        let days = store.days
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $store.filter) {
                    ForEach(HistoryStore.Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if retentionDays > 0 {
                    Text("Kept for \(retentionDays) days")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help("Older captures move to the Trash. Drag one out to keep it.")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if days.isEmpty {
                VStack(spacing: 14) {
                    Text(store.filter == .recordings ? "No recordings yet" : "No screenshots yet")
                        .foregroundStyle(.secondary)
                    if store.filter != .recordings {
                        Button("Take Screenshot", action: onCapture)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(days) { day in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(Self.dayFormatter.string(from: day.date))
                                    .font(.headline)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16)], spacing: 16) {
                                    ForEach(day.captures) { capture in
                                        CaptureTile(capture: capture, store: store, onOpen: onOpen)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}

/// Click to edit, drag to use elsewhere, hover for Copy and Trash.
private struct CaptureTile: View {
    let capture: Capture
    let store: HistoryStore
    let onOpen: (URL) -> Void

    @State private var thumbnail: NSImage?
    @State private var duration: String?
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { onOpen(capture.url) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering ? 0.10 : 0.05))
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .padding(8)
                    }
                    if capture.isRecording {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(.black.opacity(0.6)))
                    }
                }
                .frame(height: 124)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    action(copied ? "checkmark" : "doc.on.doc", "Copy") { copy() }
                    action("trash", "Move to Trash") { store.trash(capture) }
                }
                .padding(6)
                .opacity(hovering ? 1 : 0)
            }
            .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }

            HStack {
                Text(capture.created, style: .time)
                Spacer()
                if let duration { Text(duration) }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open") { onOpen(capture.url) }
            Button("Copy") { copy() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([capture.url]) }
            Divider()
            Button("Move to Trash") { store.trash(capture) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(capture.isRecording ? "Recording" : "Screenshot")
        .task(id: capture.id) {
            thumbnail = await HistoryStore.thumbnail(for: capture, size: CGSize(width: 260, height: 124))
            duration = await HistoryStore.duration(of: capture)
        }
    }

    private func action(_ symbol: String, _ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }

    private func copy() {
        store.copy(capture)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
    }
}
