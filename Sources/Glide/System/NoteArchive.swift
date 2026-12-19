import Foundation
import GlideCore

enum NoteCommand: Equatable, Sendable {
    case save(ClipNote.Kind, String)
    case show, copyLatest
}

struct ClipNote: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case screen, selection, clipboard, text
        var name: String {
            switch self {
            case .screen: L10n.tr("notes.kind.screen")
            case .selection: L10n.tr("notes.kind.selection")
            case .clipboard: L10n.tr("notes.kind.clipboard")
            case .text: L10n.tr("notes.kind.text")
            }
        }
        var symbol: String {
            switch self {
            case .screen: "rectangle.dashed.badge.record"
            case .selection: "text.quote"
            case .clipboard: "clipboard"
            case .text: "note.text"
            }
        }
    }

    var id = UUID()
    var created = Date()
    let kind: Kind
    let source: String
    var caption: String
    var quote = ""
    var hasImage = false

    var title: String {
        let body = caption.isEmpty ? quote : caption
        return body.split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) } ?? kind.name
    }

    func matches(_ search: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [caption, quote, source, kind.name].contains { $0.localizedStandardContains(query) }
    }
}

enum NoteError: LocalizedError {
    case empty, restricted, noSelection, noClipboard, disabled, noScreenshot, noNote, tooLarge, missingImage, copy

    var errorDescription: String? {
        switch self {
        case .empty: L10n.tr("notes.error.empty")
        case .restricted: L10n.tr("notes.error.restricted")
        case .noSelection: L10n.tr("notes.error.no_selection")
        case .noClipboard: L10n.tr("notes.error.no_clipboard")
        case .disabled: L10n.tr("notes.error.disabled")
        case .noScreenshot: L10n.tr("notes.error.no_screenshot")
        case .noNote: L10n.tr("notes.error.no_note")
        case .tooLarge: L10n.tr("notes.error.too_large")
        case .missingImage: L10n.tr("notes.error.missing_image")
        case .copy: L10n.tr("notes.error.copy")
        }
    }
}

/// One private folder per note. The list reads text only. Publishing or removing a note is one move.
actor NoteArchive {
    let root: URL
    private let files = FileManager.default
    init(root: URL = URL.applicationSupportDirectory.appending(path: "Hyperglide/Notes")) { self.root = root }

    nonisolated func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func list() throws -> [ClipNote] {
        guard files.fileExists(atPath: root.path) else { return [] }
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return folders.compactMap { folder -> ClipNote? in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("note.json")),
                  let note = try? JSONDecoder().decode(ClipNote.self, from: data), note.id == id else { return nil }
            return note
        }.sorted { $0.created > $1.created }
    }

    func save(_ note: ClipNote, image: Data? = nil) throws {
        guard !note.caption.isEmpty || !note.quote.isEmpty || note.hasImage else { throw NoteError.empty }
        guard note.caption.utf8.count + note.quote.utf8.count <= 256_000,
              (image?.count ?? 0) <= 16_000_000 else { throw NoteError.tooLarge }
        let destination = directory(for: note.id)
        let json = try JSONEncoder().encode(note)
        if files.fileExists(atPath: destination.path) {
            guard image == nil, !note.hasImage || files.fileExists(atPath: destination.appendingPathComponent("image.jpg").path)
            else { throw NoteError.missingImage }
            try json.write(to: destination.appendingPathComponent("note.json"), options: .atomic)
            return
        }
        guard note.hasImage == (image?.isEmpty == false) else { throw NoteError.missingImage }
        let staging = root.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: permissions)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: permissions)
        defer { try? files.removeItem(at: staging) }
        try json.write(to: staging.appendingPathComponent("note.json"))
        try image?.write(to: staging.appendingPathComponent("image.jpg"))
        try files.moveItem(at: staging, to: destination)
    }

    func image(for id: UUID) throws -> Data {
        try Data(contentsOf: directory(for: id).appendingPathComponent("image.jpg"))
    }

    func trash(_ id: UUID) throws {
        try files.trashItem(at: directory(for: id), resultingItemURL: nil)
    }
}
