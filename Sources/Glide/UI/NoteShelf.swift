import AppKit
import Combine
import GlideCore
import SwiftUI

@MainActor
final class NoteShelf: NSObject, ObservableObject {
    @Published private(set) var notes: [ClipNote] = []
    @Published var query = ""
    @Published var selectedID: UUID?
    @Published var problem: String?
    @Published var copiedID: UUID?
    let archive: NoteArchive
    private let studioMode: GlideStudioMode
    private let offscreen: Bool
    private let read: @MainActor (ClipNote.Kind) async throws -> NoteCapture.Contents
    private var window: NSWindow?
    private var localizationCancellable: AnyCancellable?
    private var captureCancellable: AnyCancellable?

    convenience init(settings: AppSettings,
                     screenCapture: PerceptionScreenCapture? = nil,
                     studioMode: GlideStudioMode? = nil,
                     offscreen: Bool = false) {
        let capture = screenCapture ?? NoteCapture.sharedScreenCapture
        self.init(archive: NoteArchive(), studioMode: studioMode, offscreen: offscreen) {
            try await NoteCapture.read($0, settings: settings, screenCapture: capture)
        }
    }

    init(archive: NoteArchive,
         studioMode: GlideStudioMode? = nil,
         offscreen: Bool = false,
         read: @escaping @MainActor (ClipNote.Kind) async throws -> NoteCapture.Contents) {
        self.archive = archive
        self.studioMode = studioMode ?? .shared
        self.offscreen = offscreen
        self.read = read
        super.init()
        captureCancellable = self.studioMode.$showNoteShelfInCapture
            .removeDuplicates()
            .sink { [weak self] allowed in
                self?.applyCaptureVisibility(allowed: allowed)
            }
    }

    var windowSharingTypeForTesting: NSWindow.SharingType? { window?.sharingType }
    var isWindowOpenForTesting: Bool { window != nil }

    func closeWindowForTesting() {
        window?.close()
    }

    var filtered: [ClipNote] { notes.filter { $0.matches(query) } }
    var selected: ClipNote? {
        let visible = filtered
        return visible.first { $0.id == selectedID } ?? visible.first
    }

    func perform(_ command: NoteCommand) async throws -> String {
        switch command {
        case .show:
            try await reload()
            showWindow()
            return ""
        case .copyLatest:
            guard let note = try await archive.list().first else { throw NoteError.noNote }
            try await copy(note)
            return L10n.tr("notes.feedback.copied_latest")
        case .save(let kind, let caption):
            let target = NSWorkspace.shared.frontmostApplication
            let source = kind != .clipboard && target?.processIdentifier != ProcessInfo.processInfo.processIdentifier
                ? target?.localizedName ?? "" : ""
            if kind == .text && caption.isEmpty { throw NoteError.empty }
            let captured = try await read(kind)
            try Task.checkCancellation()
            let note = ClipNote(kind: kind, source: source, caption: caption, quote: captured.quote,
                                hasImage: captured.jpeg != nil)
            try await archive.save(note, image: captured.jpeg)
            if window?.isVisible == true { try await reload(select: note.id) }
            return L10n.tr("notes.feedback.saved")
        }
    }

    func reload(select id: UUID? = nil) async throws {
        notes = try await archive.list()
        query = ""
        copiedID = nil
        selectedID = id ?? notes.first?.id
    }

    func save(_ note: ClipNote) async throws {
        try await archive.save(note)
        try await reload(select: note.id)
    }

    func remove(_ note: ClipNote) async throws {
        try await archive.trash(note.id)
        notes.removeAll { $0.id == note.id }
        selectedID = filtered.first?.id
    }

    func copy(_ note: ClipNote, to board: NSPasteboard = .general) async throws {
        let image = note.hasImage ? try await archive.image(for: note.id) : nil
        try NoteCapture.copy(note, image: image, to: board)
        copiedID = note.id
    }

    private func applyCaptureVisibility(allowed: Bool) {
        guard let window else { return }
        let target: NSWindow.SharingType = allowed ? .readOnly : .none
        if window.sharingType != target {
            window.sharingType = target
        }
    }

    private func showWindow() {
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 800, height: 526)
            let window = UIEditableWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                          backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.title = L10n.format("notes.window_title", Brand.name)
            localizationCancellable = AppLocalization.shared.$revision.sink { [weak self] _ in
                self?.window?.title = L10n.format("notes.window_title", Brand.name)
            }
            window.backgroundColor = SettingsTheme.nsCanvas
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: NoteShelfView(shelf: self))
            host.sizingOptions = [.minSize]
            window.contentView = host
            window.center()
            window.delegate = self
            self.window = window
        }
        applyCaptureVisibility(allowed: studioMode.showNoteShelfInCapture)
        if offscreen {
            window?.alphaValue = 0
            window?.ignoresMouseEvents = true
            window?.orderFrontRegardless()
        } else {
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
        }
    }
}

extension NoteShelf: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        window = nil
        notes = []
        selectedID = nil
        query = ""
    }
}

struct NoteShelfView: View {
    @ObservedObject var shelf: NoteShelf
    @State private var editing: ClipNote?
    @State private var deleting: ClipNote?
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 266)
            Rectangle().fill(SettingsTheme.hairline).frame(width: 1)
            Group {
                if let note = shelf.selected {
                    NoteDetail(shelf: shelf, note: note, edit: { editing = note }, remove: { deleting = note })
                        .id(note.id)
                } else {
                    empty
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 656, minHeight: 416)
        .background(SettingsTheme.canvas)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .sheet(item: $editing) { note in
            NoteEditor(shelf: shelf, draft: note)
        }
        .alert(l10n.tr("notes.alert.trash_title"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { note in
            Button(l10n.tr("notes.alert.cancel"), role: .cancel) {}
            Button(l10n.tr("notes.alert.trash_confirm"), role: .destructive) {
                Task {
                    do { try await shelf.remove(note) } catch { shelf.problem = error.localizedDescription }
                }
            }
        }
        .alert(l10n.tr("notes.alert.error_title"), isPresented: Binding(get: { shelf.problem != nil }, set: { if !$0 { shelf.problem = nil } })) {
            Button(l10n.tr("notes.ok")) {}
        } message: { Text(shelf.problem ?? "") }
        .onChange(of: shelf.selectedID) { _, _ in shelf.copiedID = nil }
        .onExitCommand { NSApp.keyWindow?.performClose(nil) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(l10n.tr("notes.sidebar.title")).font(.system(size: 21, weight: .semibold))
                Text("\(shelf.notes.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button { editing = ClipNote(kind: .text, source: "", caption: "") } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: 15)).foregroundStyle(Color.uiAccent)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n")
                .help(l10n.tr("notes.new.help"))
                .accessibilityLabel(l10n.tr("notes.new.a11y"))
            }
            .padding(.horizontal, 8)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(l10n.tr("notes.search.placeholder"), text: $shelf.query)
                    .textFieldStyle(.plain)
                if !shelf.query.isEmpty {
                    Button { shelf.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(l10n.tr("notes.search.clear_a11y"))
                }
            }
            .padding(9)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 4)
            ScrollView {
                let visible = shelf.filtered
                let selected = shelf.selected?.id
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(visible) { note in
                        Button { shelf.selectedID = note.id } label: {
                            HStack(spacing: 10) {
                                Image(systemName: note.kind.symbol)
                                    .foregroundStyle(selected == note.id ? Color.uiAccent : Color.secondary)
                                    .frame(width: 30, height: 30)
                                    .background(.white.opacity(0.05), in: Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(note.title).lineLimit(2).font(.system(size: 13, weight: .medium))
                                    Text(note.source.isEmpty ? note.kind.name : note.source).lineLimit(1)
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(selected == note.id ? SettingsTheme.rowActive : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Label(l10n.tr("notes.local_only"), systemImage: "lock")
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 7)
        }
        .padding(.horizontal, 12).padding(.vertical, 18)
        .background(SettingsTheme.sidebar)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: shelf.notes.isEmpty ? "bookmark" : "magnifyingglass")
                .font(.title2).foregroundStyle(Color.uiAccent)
            if shelf.notes.isEmpty {
                Text(l10n.tr("notes.empty.title")).font(.title3.weight(.semibold))
                Text(l10n.tr("notes.empty.subtitle")).foregroundStyle(.secondary)
                ForEach([l10n.tr("notes.empty.example1"), l10n.tr("notes.empty.example2"),
                         l10n.tr("notes.empty.example3"), l10n.tr("notes.empty.example4")], id: \.self) {
                    Text($0).font(.system(size: 13, weight: .medium))
                }
            } else {
                Text(l10n.tr("notes.empty.no_matches")).font(.headline)
                Button(l10n.tr("notes.empty.clear_search")) { shelf.query = "" }
            }
        }
        .padding(24)
    }
}

private struct NoteDetail: View {
    @ObservedObject var shelf: NoteShelf
    let note: ClipNote
    let edit: () -> Void
    let remove: () -> Void
    @State private var image: NSImage?
    @State private var missing = false
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Label(note.kind.name, systemImage: note.kind.symbol)
                    .foregroundStyle(Color.uiAccent)
                Spacer()
                Button(action: edit) { Image(systemName: "pencil") }
                    .help(l10n.tr("notes.detail.edit_help")).accessibilityLabel(l10n.tr("notes.detail.edit_help"))
                Button(action: remove) { Image(systemName: "trash") }
                    .help(l10n.tr("notes.detail.delete_help")).accessibilityLabel(l10n.tr("notes.detail.delete_help"))
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13, weight: .medium))
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if note.hasImage {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 13))
                                .accessibilityLabel(l10n.tr("notes.detail.image_a11y"))
                        } else if missing {
                            Text(l10n.tr("notes.detail.image_unavailable")).foregroundStyle(.secondary)
                        } else { ProgressView() }
                    }
                    if !note.caption.isEmpty {
                        Text(note.caption).font(.system(size: 19, weight: .medium))
                            .lineSpacing(4).textSelection(.enabled)
                    }
                    if !note.quote.isEmpty {
                        Text(note.quote).textSelection(.enabled).lineSpacing(3)
                            .font(.system(size: 14))
                            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 14))
                    }
                    Text([note.source, note.created.formatted(date: .abbreviated, time: .shortened)]
                        .filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(l10n.tr("notes.detail.reveal_finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([shelf.archive.directory(for: note.id)])
                }.buttonStyle(.borderless).foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task {
                        do { try await shelf.copy(note) } catch { shelf.problem = error.localizedDescription }
                    }
                } label: {
                    let done = shelf.copiedID == note.id
                    Label(l10n.tr(done ? "notes.detail.copied" : (note.hasImage ? "notes.detail.copy_image" : "notes.detail.copy_text")),
                          systemImage: done ? "checkmark" : "doc.on.doc")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent).tint(.uiAccent).controlSize(.large)
            }
        }
        .padding(26)
        .task(id: note.id) {
            guard note.hasImage else { return }
            if let data = try? await shelf.archive.image(for: note.id), !Task.isCancelled {
                image = NSImage(data: data)
            }
            missing = image == nil
        }
    }
}

private struct NoteEditor: View {
    @ObservedObject var shelf: NoteShelf
    @State var draft: ClipNote
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var error: String?
    @ObservedObject private var l10n = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.tr(draft.kind == .text ? "notes.editor.note_title" : "notes.editor.caption_title")).font(.headline)
            TextEditor(text: $draft.caption).focused($focused)
                .scrollContentBackground(.hidden).padding(10).frame(height: 140)
                .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 12))
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(l10n.tr("notes.editor.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l10n.tr("notes.editor.save")) {
                    Task {
                        draft.caption = draft.caption.trimmingCharacters(in: .whitespacesAndNewlines)
                        do { try await shelf.save(draft); dismiss() } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(.uiAccent)
            }
        }
        .padding(22).frame(width: 430).background(SettingsTheme.canvas)
        .onAppear { focused = true }
    }
}
