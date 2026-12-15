import Foundation

/// The release notes that ship inside the app (`docs/releases`), so they can be read offline
/// and always match the version in use.
enum ReleaseNotes {
    struct Entry: Identifiable, Equatable {
        var id: String { version }
        let version: String
        let markdown: String
    }

    static let lastSeenKey = "lastSeenReleaseNotesVersion"

    /// Newest first.
    static func all(in bundle: Bundle = .main) -> [Entry] {
        let urls = bundle.urls(forResourcesWithExtension: "md", subdirectory: "releases") ?? []
        return urls.compactMap { url -> Entry? in
            let version = url.deletingPathExtension().lastPathComponent
            guard isVersion(version), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return Entry(version: version, markdown: text)
        }
        .sorted { compare($0.version, $1.version) == .orderedDescending }
    }

    nonisolated static func isVersion(_ text: String) -> Bool {
        text.wholeMatch(of: /[0-9]{1,4}(\.[0-9]{1,4}){1,3}/) != nil
    }

    /// Compare dotted versions by number, so 0.1.10 is newer than 0.1.9.
    nonisolated static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let left = a.split(separator: ".").map { Int($0) ?? 0 }, right = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(left.count, right.count) {
            let x = i < left.count ? left[i] : 0, y = i < right.count ? right[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// The version to show "What's New" for: set when the app is newer than the last version
    /// that was shown, and never on a first launch (nothing to be new compared with).
    static func versionToAnnounce(current: String, lastSeen: String?, available: [Entry]) -> String? {
        guard let lastSeen, !lastSeen.isEmpty, compare(current, lastSeen) == .orderedDescending,
              available.contains(where: { $0.version == current }) else { return nil }
        return current
    }
}
