import Foundation

enum FinderAction: String, Codable, Sendable, CaseIterable {
    case open, extractHere, extractTo, compressZip, compress
}

struct FinderActionPayload: Codable, Sendable, Equatable {
    let version: Int
    let id: UUID
    let action: FinderAction
    let createdAt: TimeInterval
    let paths: [String]

    init(version: Int = 1, id: UUID = UUID(), action: FinderAction,
         createdAt: TimeInterval = Date().timeIntervalSince1970, paths: [String]) {
        self.version = version
        self.id = id
        self.action = action
        self.createdAt = createdAt
        self.paths = paths
    }

    // Includes the scheme and query. Tested through NSWorkspace with a sandboxed sender.
    static let byteLimit = 16_384
    private static let prefix = "macunzip://finder/v1?data="
    static let fallback = URL(string: "macunzip://finder/v1?err=too_many")!
    static let unavailable = URL(string: "macunzip://finder/v1?err=delivery")!

    func encodedURL() -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard !paths.isEmpty, paths.count <= Self.byteLimit / 3,
              let data = try? encoder.encode(self), data.count <= Self.byteLimit else { return nil }
        let text = Self.prefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard text.utf8.count <= Self.byteLimit else { return nil }
        return URL(string: text)
    }

    static func decode(_ url: URL, now: Date = Date()) -> Self? {
        let text = url.absoluteString
        guard text.utf8.count <= byteLimit, text.hasPrefix(prefix) else { return nil }
        let raw = text.dropFirst(prefix.count)
        guard raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let base64 = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.version == 1, !value.paths.isEmpty,
              (-10...120).contains(now.timeIntervalSince1970 - value.createdAt) else { return nil }
        return value
    }

    /// A scheme is public. Never interpret path text as another URL, resolve
    /// traversal components, follow a selected link, or accept a partial batch.
    func validatedURLs() -> [URL]? {
        var urls = [URL]()
        for path in paths {
            guard path.hasPrefix("/"), path != "/", !path.contains("//"), !path.utf8.contains(0),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
            let url = URL(fileURLWithPath: path)
            // /tmp and /var are system aliases on macOS. Reject other
            // redirects inside an untrusted path, including ancestor links.
            let expected = url.standardizedFileURL.path
            guard url.resolvingSymlinksInPath().path == expected,
                  let values = try? url.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .volumeIsLocalKey
            ]), values.volumeIsLocal == true, values.isSymbolicLink == false,
                values.isRegularFile == true || values.isDirectory == true else { return nil }
            urls.append(url)
        }
        return urls.isEmpty ? nil : urls
    }
}

struct FinderRequestHistory {
    private static let key = "finder.recentRequestIDs"
    private let defaults: UserDefaults?
    private var accepted: [String: TimeInterval]

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        accepted = defaults?.dictionary(forKey: Self.key) as? [String: TimeInterval] ?? [:]
    }

    mutating func accept(_ payload: FinderActionPayload, now: Date = Date()) -> Bool {
        accepted = accepted.filter { now.timeIntervalSince1970 - $0.value <= 120 }
        guard accepted[payload.id.uuidString] == nil else { return false }
        accepted[payload.id.uuidString] = payload.createdAt
        defaults?.set(accepted, forKey: Self.key)
        return true
    }
}
