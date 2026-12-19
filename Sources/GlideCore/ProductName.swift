import Foundation

/// The product's name as people read it and say it. Identifiers (bundle id, folders, modules, the executable)
/// keep the original name Glide, so permissions, settings and downloaded models survive the rename.
public enum ProductName {
    /// The name on screen.
    public static let display = "Hyperglide"

    /// The single word every spoken form becomes before phrases are compared. Phrase tables use this one.
    public static let spoken = "hyperglide"

    /// What people say and what speech recognition makes of it, lowercase and without Polish diacritics.
    /// Add a new mishearing here and every command that names the app understands it.
    public static let spokenForms: [String] = [
        "hyperglide", "hyper glide", "hajperglajd", "hajper glajd", "hiperglajd",
        // The name before the fork. People still say it.
        "glide", "glajd",
    ]

    private static let spokenWords: [[String]] = spokenForms
        .map { $0.split(separator: " ").map(String.init) }
        .sorted { $0.count > $1.count }

    /// `words` (normalized) with every spoken form of the name replaced by `spoken`.
    public static func canonicalized(_ words: [String]) -> [String] {
        var result: [String] = []
        var rest = words[...]
        while let word = rest.first {
            if let form = spokenWords.first(where: { rest.starts(with: $0) }) {
                result.append(spoken)
                rest = rest.dropFirst(form.count)
            } else {
                result.append(word)
                rest = rest.dropFirst()
            }
        }
        return result
    }
}
