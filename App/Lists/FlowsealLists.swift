import Foundation

/// The lists and fake packets that ship with Flowseal's Windows bundle.
///
/// They are copied into the App Group on first launch so tpws and the UDP
/// relay can read them from the shared container. The same files can be
/// refreshed from Flowseal's repository once a day.
nonisolated enum FlowsealLists {
    struct Entry: Sendable {
        let name: String
        let fileName: String
        let url: URL
        let kind: ListKind
    }

    static let general = Entry(
        name: "list-general",
        fileName: "lists/flowseal-general.txt",
        url: URL(string: "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/lists/list-general.txt")!,
        kind: .domains)
    static let google = Entry(
        name: "list-google",
        fileName: "lists/flowseal-google.txt",
        url: URL(string: "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/lists/list-google.txt")!,
        kind: .domains)
    static let exclude = Entry(
        name: "list-exclude",
        fileName: "lists/flowseal-exclude.txt",
        url: URL(string: "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/lists/list-exclude.txt")!,
        kind: .domains)
    static let ipset = Entry(
        name: "ipset-all",
        fileName: "lists/flowseal-ipset.txt",
        url: URL(string: "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/.service/ipset-service.txt")!,
        kind: .addresses)

    static let all = [general, google, exclude, ipset]
    static let refreshInterval: TimeInterval = 24 * 60 * 60

    static func destination(_ entry: Entry) -> URL { AppGroup.url(relative: entry.fileName) }

    /// Copies the bundled lists and fakes when they are missing or when the
    /// app has been updated with a newer bundle.
    static func installIfNeeded() {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppGroup.listsFolder, withIntermediateDirectories: true)
        try? fm.createDirectory(at: AppGroup.container.appending(path: "fakes", directoryHint: .isDirectory),
                                withIntermediateDirectories: true)
        for entry in all {
            guard let bundled = bundleURL(entry.name, extension: "txt", subdirectory: "flowseal/lists") else { continue }
            let destination = destination(entry)
            let bundledDate = (try? bundled.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let destinationDate = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if !fm.fileExists(atPath: destination.path)
                || (bundledDate ?? .distantPast) > (destinationDate ?? .distantPast) {
                try? fm.removeItem(at: destination)
                try? fm.copyItem(at: bundled, to: destination)
            }
        }
        let fakes = Bundle.main.urls(forResourcesWithExtension: "bin", subdirectory: "flowseal/fakes") ?? []
        for fake in fakes {
            let destination = AppGroup.url(relative: "fakes/\(fake.lastPathComponent)")
            let bundledDate = (try? fake.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let destinationDate = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard !fm.fileExists(atPath: destination.path)
                    || (bundledDate ?? .distantPast) > (destinationDate ?? .distantPast) else { continue }
            try? fm.removeItem(at: destination)
            try? fm.copyItem(at: fake, to: destination)
        }
    }

    /// Downloads the lists; keeps the old file when a download fails.
    /// Returns how many files were replaced.
    @discardableResult
    static func updateAll() async -> Int {
        var updated = 0
        for entry in all {
            do {
                let request = URLRequest(url: entry.url, cachePolicy: .reloadIgnoringLocalCacheData,
                                         timeoutInterval: 30)
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
                // Keep Flowseal's file byte-for-byte. Normalizing it would drop
                // strict-match entries such as ^dns.google.
                let raw = try await Task.detached {
                    Gzip.isGzip(data) ? try Gzip.decompress(data) : data
                }.value
                guard raw.count <= 16 << 20, !raw.prefix(4096).contains(0),
                      let text = String(data: raw, encoding: .utf8),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let head = text.drop(while: \.isWhitespace).prefix(64).lowercased()
                guard !head.hasPrefix("<!doctype"), !head.hasPrefix("<html") else { continue }
                try FileManager.default.createDirectory(at: AppGroup.listsFolder, withIntermediateDirectories: true)
                try text.write(to: destination(entry), atomically: true, encoding: .utf8)
                updated += 1
            } catch {
                // Keep the last good file. The site list row shows its own error.
            }
        }
        if updated > 0 { AppGroup.defaults.set(Date.now, forKey: "flowsealListsUpdated") }
        return updated
    }

    static var lastUpdate: Date? { AppGroup.defaults.object(forKey: "flowsealListsUpdated") as? Date }

    static var isDue: Bool {
        guard let lastUpdate else { return true }
        return Date.now.timeIntervalSince(lastUpdate) > refreshInterval
    }

    /// One automatic update a day; returns true when files changed.
    @discardableResult
    static func updateIfDue() async -> Bool {
        guard isDue else { return false }
        return await updateAll() > 0
    }

    // MARK: - Bundle lookup

    private static func bundleURL(_ name: String, extension ext: String, subdirectory: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }
}
