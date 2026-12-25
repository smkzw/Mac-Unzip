import ArchiveKit
import Foundation

/// How the list is ordered. Folders stay on top either way.
struct SortRule: Sendable, Equatable, Codable {
    enum Key: String, Sendable, Codable, CaseIterable {
        case name, size, modified, kind
        /// What `NSTableColumn` is sorted by.
        var column: String { "mu.column.\(rawValue)" }
    }

    var key: Key = .name
    var ascending = true
}

/// One line of the list, worded and ready: the main thread only shows it.
struct Row: Sendable, Equatable, Identifiable {
    let id: Int
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymlink: Bool
    let isUnsafe: Bool
    let isEncrypted: Bool
    let rawSize: UInt64
    let rawPackedSize: UInt64
    let rawModified: Int64?
    var kind: String { Format.kind(isDirectory: isDirectory, isSymlink: isSymlink, ext: name.pathExtensionLowercased) }
    var size: String {
        if isDirectory {
            return rawSize > 0 ? L("%lld 个文件 · %@", count ?? 0, Format.size(rawSize)) : L("%lld 个文件", count ?? 0)
        }
        return isSymlink ? "—" : Format.size(rawSize)
    }
    var packedSizeText: String {
        isDirectory || isSymlink || rawPackedSize == 0 ? "—" : Format.size(rawPackedSize)
    }
    var ratioText: String {
        isDirectory || isSymlink || rawPackedSize == 0 ? "—" : (Format.ratio(rawPackedSize, rawSize) ?? "—")
    }
    var modified: String { Format.date(rawModified) }
    /// An extension, or "folder", "alias", "unsafe": the key of the row's icon.
    let icon: String
    /// Entries below a folder.
    let count: Int?
}

/// The archive as folders, built away from the main thread once per listing.
/// A node is an entry of the archive, or a folder the archive only implied by
/// storing `dir/file` and never `dir/`; those get ids past the last entry.
struct EntryTree: Sendable, Equatable {
    struct Node: Sendable, Equatable {
        var name: String
        var path: String
        var isDirectory: Bool
        var isSymlink: Bool
        var isUnsafe: Bool
        var isEncrypted: Bool
        /// For a folder: everything below it.
        var size: UInt64
        var packedSize: UInt64
        var modified: Int64?
        var children: [Int] = []
        var isImplied = false
    }

    let nodes: [Node]
    let topLevel: [Int]
    let entryCount: Int
    /// Entries below each folder.
    let counts: [Int]
    /// Images and videos in archive order.
    let media: [Int]
    /// Folders with a picture or a video somewhere below them.
    private let galleryFolders: Set<Int>
    private let parents: [Int?]
    private let sortKeys: [[UInt8]]
    private let folded: [String]

    init(entries: [Entry]) {
        var nodes: [Node] = []
        nodes.reserveCapacity(entries.count * 2)
        var parents: [Int?] = []
        parents.reserveCapacity(entries.count * 2)
        var folderIDs: [String: Int] = [:]
        var topLevel: [Int] = []

        for entry in entries {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            nodes.append(Node(
                name: entry.isUnsafe ? entry.path : parts.last.map(String.init) ?? entry.path, path: entry.path, isDirectory: entry.isDirectory,
                isSymlink: entry.isSymlink, isUnsafe: entry.isUnsafe, isEncrypted: entry.isEncrypted,
                size: entry.isDirectory || entry.isSymlink ? 0 : entry.size,
                packedSize: entry.isDirectory || entry.isSymlink ? 0 : entry.packedSize,
                modified: entry.modified
            ))
            parents.append(nil)
            if entry.isDirectory, !entry.isUnsafe { folderIDs[entry.path] = entry.id }
        }
        let entryCount = entries.count

        // Hang every entry under its folder, making the folders the archive left out.
        for id in entries.indices {
            let parts = nodes[id].path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            // An unsafe path (`..`, an absolute path) is shown at the top as it is stored.
            if parts.count <= 1 || nodes[id].isUnsafe {
                topLevel.append(id)
                continue
            }
            var prefix = ""
            var parent: Int?
            for (depth, part) in parts.dropLast().enumerated() {
                prefix = prefix.isEmpty ? part : prefix + "/" + part
                if let known = folderIDs[prefix] {
                    parent = known
                    continue
                }
                let folder = nodes.count
                nodes.append(Node(
                    name: part, path: prefix, isDirectory: true, isSymlink: false, isUnsafe: false, isEncrypted: false,
                    size: 0, packedSize: 0, modified: nil, isImplied: true
                ))
                parents.append(parent)
                folderIDs[prefix] = folder
                if depth == 0 { topLevel.append(folder) } else if let parent { nodes[parent].children.append(folder) }
                parent = folder
            }
            parents[id] = parent
            if let parent { nodes[parent].children.append(id) }
        }

        // Folders take the size and the count of what is below them, deepest first.
        var counts = [Int](repeating: 0, count: nodes.count)
        let byDepth = nodes.indices.sorted { Self.depth(nodes[$0].path) > Self.depth(nodes[$1].path) }
        for id in byDepth {
            counts[id] += nodes[id].isDirectory ? 0 : 1
            guard let parent = parents[id] else { continue }
            nodes[parent].size += nodes[id].size
            nodes[parent].packedSize += nodes[id].packedSize
            counts[parent] += counts[id]
        }

        let sortKeys = nodes.map { $0.name.nameSortKey }
        let folded = nodes.map { $0.path.precomposedStringWithCanonicalMapping.lowercased() }
        let media = nodes.indices.filter { Media.isMedia(nodes[$0].name) }
        var galleryFolders = Set<Int>()
        for id in media {
            var parent = parents[id]
            while let folder = parent, !galleryFolders.contains(folder) {
                galleryFolders.insert(folder)
                parent = parents[folder]
            }
        }

        self.nodes = nodes
        self.topLevel = topLevel
        self.entryCount = entryCount
        self.counts = counts
        self.media = media
        self.galleryFolders = galleryFolders
        self.parents = parents
        self.sortKeys = sortKeys
        self.folded = folded
    }

    private static func depth(_ path: String) -> Int {
        path.split(separator: "/", omittingEmptySubsequences: true).count
    }

    func contains(_ id: Int) -> Bool { nodes.indices.contains(id) }

    /// Nil for the top level.
    func children(of folder: Int?) -> [Int] {
        guard let folder else { return topLevel }
        return contains(folder) ? nodes[folder].children : []
    }

    /// Nil at the top level or for an unsafe entry.
    func parent(of id: Int) -> Int? {
        contains(id) ? parents[id] : nil
    }

    func node(_ id: Int) -> Node? {
        contains(id) ? nodes[id] : nil
    }

    /// Every stored entry below a folder, the folder itself included.
    func descendants(of id: Int) -> [Int] {
        guard contains(id) else { return [] }
        var result: [Int] = []
        var stack = [id]
        while let next = stack.popLast() {
            if !nodes[next].isImplied { result.append(next) }
            stack.append(contentsOf: nodes[next].children)
        }
        return result
    }

    /// Non-directory entries in this subtree, matching the list (links included).
    func fileCount(of id: Int) -> Int { contains(id) ? counts[id] : 0 }

    /// Stored descendants, excluding this folder and implied folders.
    func descendantCount(of id: Int) -> Int { descendants(of: id).filter { $0 != id }.count }

    /// Unsafe paths first, then folders and files, each in the order asked for.
    func sorted(_ ids: [Int], by rule: SortRule) -> [Int] {
        let byName: (Int, Int) -> Bool = { sortKeys[$0].lexicographicallyPrecedes(sortKeys[$1]) }
        let order: (Int, Int) -> Bool
        switch rule.key {
        case .name:
            order = byName
        case .size:
            order = { nodes[$0].size != nodes[$1].size ? nodes[$0].size < nodes[$1].size : byName($0, $1) }
        case .modified:
            order = { nodes[$0].modified != nodes[$1].modified ? (nodes[$0].modified ?? 0) < (nodes[$1].modified ?? 0) : byName($0, $1) }
        case .kind:
            order = {
                let left = nodes[$0].name.pathExtensionLowercased, right = nodes[$1].name.pathExtensionLowercased
                return left != right ? left < right : byName($0, $1)
            }
        }
        var unsafe: [Int] = [], folders: [Int] = [], files: [Int] = []
        for id in ids where contains(id) {
            if nodes[id].isUnsafe { unsafe.append(id) }
            else if nodes[id].isDirectory { folders.append(id) }
            else { files.append(id) }
        }
        unsafe.sort(by: order)
        folders.sort(by: order)
        files.sort(by: order)
        if !rule.ascending {
            unsafe.reverse()
            folders.reverse()
            files.reverse()
        }
        return unsafe + folders + files
    }

    /// Entries whose path holds `text`, best matches first. Folders the
    /// archive implied are not among them: they have nothing to extract.
    struct SearchResult: Sendable {
        let ids: [Int]
        let totalMatches: Int
        var isTruncated: Bool { totalMatches > ids.count }
    }

    func totalSize(of id: Int) -> Int64 { contains(id) ? Int64(clamping: nodes[id].size) : 0 }

    func normalizedSelection(_ ids: Set<Int>) -> Set<Int> {
        Set(ids.filter { id in
            guard contains(id) else { return false }
            var p = parent(of: id)
            while let ancestor = p {
                if ids.contains(ancestor) { return false }
                p = parent(of: ancestor)
            }
            return true
        })
    }

    func search(_ text: String, limit: Int = 1_000) -> [Int] { searchResult(text, limit: limit).ids }

    func searchResult(_ text: String, limit: Int = 1_000) -> SearchResult {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
        guard !query.isEmpty else { return SearchResult(ids: [], totalMatches: 0) }
        var matches: [(id: Int, rank: UInt8, length: Int)] = []
        for id in nodes.indices where !nodes[id].isImplied && folded[id].contains(query) {
            if Task.isCancelled { return SearchResult(ids: [], totalMatches: 0) }
            let name = sortKeys[id]
            let rank: UInt8 = name.starts(with: Array(query.utf8)) ? 0 : 1
            matches.append((id, rank, nodes[id].path.count))
        }
        matches.sort { left, right in
            left.rank != right.rank ? left.rank < right.rank : (left.length != right.length ? left.length < right.length : byName(left.id, right.id))
        }
        return SearchResult(ids: matches.prefix(max(0, limit)).map(\.id), totalMatches: matches.count)
    }

    private func byName(_ left: Int, _ right: Int) -> Bool {
        sortKeys[left].lexicographicallyPrecedes(sortKeys[right])
    }

    func rows(_ ids: [Int]) -> [Row] {
        ids.map { id in
            let node = nodes[id]
            let icon: String
            if node.isUnsafe {
                icon = "unsafe"
            } else if node.isDirectory {
                icon = "folder"
            } else {
                icon = node.isSymlink ? "alias" : node.name.pathExtensionLowercased
            }
            let count = node.isDirectory ? counts[id] : nil
            return Row(
                id: id, name: node.name, path: node.path, isDirectory: node.isDirectory,
                isSymlink: node.isSymlink, isUnsafe: node.isUnsafe, isEncrypted: node.isEncrypted,
                rawSize: node.size, rawPackedSize: node.packedSize,
                rawModified: node.modified, icon: icon, count: count
            )
        }
    }

    /// The folders from the top down to `folder`, for the path bar.
    func breadcrumb(to folder: Int?) -> [(id: Int?, name: String)] {
        var chain: [(Int?, String)] = []
        var current = folder
        while let id = current, contains(id) {
            chain.append((id, nodes[id].name))
            current = parents[id]
        }
        chain.reverse()
        return [(nil, "")] + chain
    }

    /// What the gallery lists: pictures, video, and folders holding either.
    func isGalleryItem(_ id: Int) -> Bool {
        nodes[id].isDirectory ? galleryFolders.contains(id) : Media.isMedia(nodes[id].name)
    }

    /// Whether the gallery has anything to show in `folder`.
    func hasMedia(below folder: Int?) -> Bool {
        folder.map { galleryFolders.contains($0) } ?? !media.isEmpty
    }
}
