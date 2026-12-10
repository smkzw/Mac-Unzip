import XCTest
@testable import ArchiveKit

/// Builds small archives byte by byte, so that tests of the readers need no
/// external tool: a ZIP writer (stored, or any method with ready-made bytes),
/// a ustar writer and a gzip wrapper.
enum Fixture {
    // MARK: ZIP

    struct ZipMember {
        var name: [UInt8]
        var data = Data()
        /// Unix mode in the high 16 bits of the external attributes.
        var mode: UInt32 = 0o100644
        /// 0 stores the bytes as they are; any other method needs `packed`.
        var method: UInt16 = 0
        var packed: Data?

        static func text(_ name: String, _ content: String) -> ZipMember {
            ZipMember(name: Array(name.utf8), data: Data(content.utf8))
        }

        static func folder(_ name: String) -> ZipMember {
            ZipMember(name: Array((name + "/").utf8), mode: 0o040755)
        }

        /// ZIP keeps a link's target as the entry's content.
        static func link(_ name: String, to target: String) -> ZipMember {
            ZipMember(name: Array(name.utf8), data: Data(target.utf8), mode: 0o120777)
        }
    }

    private static func le16(_ value: UInt16) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    private static func le32(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    static func zip(_ members: [ZipMember]) -> Data {
        var out = Data()
        var central = Data()
        var offsets: [Int] = []
        for member in members {
            offsets.append(out.count)
            let packed = member.packed ?? member.data
            let crc = crc32(member.data)

            out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            out.append(contentsOf: le16(45)); out.append(contentsOf: le16(0)); out.append(contentsOf: le16(member.method))
            out.append(contentsOf: le16(0)); out.append(contentsOf: le16(0x21))
            out.append(contentsOf: le32(crc))
            out.append(contentsOf: le32(UInt32(packed.count))); out.append(contentsOf: le32(UInt32(member.data.count)))
            out.append(contentsOf: le16(UInt16(member.name.count))); out.append(contentsOf: le16(0))
            out.append(contentsOf: member.name)
            out.append(packed)

            central.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            central.append(contentsOf: le16(0x031E)); central.append(contentsOf: le16(45))
            central.append(contentsOf: le16(0)); central.append(contentsOf: le16(member.method))
            central.append(contentsOf: le16(0)); central.append(contentsOf: le16(0x21))
            central.append(contentsOf: le32(crc))
            central.append(contentsOf: le32(UInt32(packed.count))); central.append(contentsOf: le32(UInt32(member.data.count)))
            central.append(contentsOf: le16(UInt16(member.name.count))); central.append(contentsOf: le16(0)); central.append(contentsOf: le16(0))
            central.append(contentsOf: le16(0)); central.append(contentsOf: le16(0)); central.append(contentsOf: le32(member.mode << 16))
            central.append(contentsOf: le32(UInt32(offsets.last!)))
            central.append(contentsOf: member.name)
        }
        let directoryOffset = out.count
        out.append(central)
        out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        out.append(contentsOf: le16(0)); out.append(contentsOf: le16(0))
        out.append(contentsOf: le16(UInt16(members.count))); out.append(contentsOf: le16(UInt16(members.count)))
        out.append(contentsOf: le32(UInt32(central.count))); out.append(contentsOf: le32(UInt32(directoryOffset)))
        out.append(contentsOf: le16(0))
        return out
    }

    /// A DEFLATE stream of stored blocks only: valid for method 8, and the only
    /// kind of "deflate64" (method 9) that can be written without an encoder.
    static func storedDeflate(_ data: Data) -> Data {
        var out = Data()
        var start = 0
        repeat {
            let end = min(start + 65_535, data.count)
            let length = UInt16(end - start)
            out.append(end >= data.count ? 1 : 0)
            out.append(contentsOf: le16(length)); out.append(contentsOf: le16(~length))
            out.append(data[start..<end])
            start = end
        } while start < data.count
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        let table: [UInt32] = (0..<256).map { n -> UInt32 in
            var c = UInt32(n)
            for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            return c
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: TAR

    struct TarMember {
        var name: String
        var data = Data()
        var type: Character = "0"
        var mode: UInt32 = 0o644
        var link = ""
        var modified = 1_720_000_000

        static func text(_ name: String, _ content: String) -> TarMember {
            TarMember(name: name, data: Data(content.utf8))
        }

        static func folder(_ name: String) -> TarMember { TarMember(name: name, type: "5", mode: 0o755) }

        static func link(_ name: String, to target: String) -> TarMember {
            TarMember(name: name, type: "2", mode: 0o777, link: target)
        }
    }

    static func tar(_ members: [TarMember]) -> Data {
        var out = Data()
        for member in members {
            var header = [UInt8](repeating: 0, count: 512)
            func field(_ text: String, at offset: Int) {
                let bytes = Array(text.utf8)
                header.replaceSubrange(offset..<offset + bytes.count, with: bytes)
            }
            field(member.name, at: 0)
            field(String(format: "%07o", member.mode), at: 100)
            field("0000000", at: 108)
            field("0000000", at: 116)
            field(String(format: "%011o", member.data.count), at: 124)
            field(String(format: "%011o", member.modified), at: 136)
            field("        ", at: 148)
            header[156] = UInt8(member.type.asciiValue ?? 0)
            field(member.link, at: 157)
            field("ustar", at: 257)
            header[262] = 0
            header[263] = UInt8(ascii: "0")
            header[264] = UInt8(ascii: "0")
            let sum = header.reduce(0) { $0 + Int($1) }
            field(String(format: "%06o", sum), at: 148)
            header[154] = 0
            header[155] = UInt8(ascii: " ")
            out.append(contentsOf: header)
            out.append(member.data)
            out.append(Data(repeating: 0, count: (512 - member.data.count % 512) % 512))
        }
        out.append(Data(repeating: 0, count: 1024))
        return out
    }

    /// `data` as a lone gzip stream, readable by every gzip tool.
    static func gzip(_ data: Data) -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03])
        out.append(contentsOf: storedDeflate(data))
        out.append(contentsOf: le32(crc32(data)))
        out.append(contentsOf: le32(UInt32(data.count)))
        return out
    }

    // MARK: File system

    /// A fresh folder with an engine that writes nothing outside it.
    static func workspace() throws -> (root: URL, engine: ArchiveEngine) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archivekit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return (root, ArchiveEngine(configuration: .ephemeral))
    }

    static func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    static func folder(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Every item below `folder` in reading order, links included and never followed.
    static func contents(_ folder: URL) -> [String] {
        var result: [String] = []
        func walk(_ prefix: String) {
            let base = prefix.isEmpty ? folder : folder.appendingPathComponent(prefix)
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).sorted() {
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                result.append(relative)
                if isDirectory(base.appendingPathComponent(name)) { walk(relative) }
            }
        }
        walk("")
        return result
    }

    /// Everything below `folder` that is not a folder: files and links.
    static func files(_ folder: URL) -> [String] {
        contents(folder).filter { !isDirectory(folder.appendingPathComponent($0)) }
    }

    static func isDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    static func text(at url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    static func mode(of url: URL) -> mode_t {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_mode & 0o777 : 0
    }

    static func inode(of url: URL) -> UInt64 {
        var st = stat()
        return lstat(url.path, &st) == 0 ? UInt64(st.st_ino) : 0
    }

    static func modified(of url: URL) -> Int {
        var st = stat()
        return lstat(url.path, &st) == 0 ? Int(st.st_mtimespec.tv_sec) : 0
    }

    static func linkTarget(of url: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
    }

    static func attribute(_ name: String, at url: URL) -> Data? {
        let path = url.path
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        var data = Data(count: size)
        _ = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return data
    }

    static func setAttribute(_ name: String, to data: Data, at url: URL) throws {
        XCTAssertEqual(setxattr(url.path, name, [UInt8](data), data.count, 0, 0), 0)
    }

    /// What an archive has to keep: a text, a script, a link that stays inside,
    /// an empty folder, a Chinese name, and Finder clutter that must stay out.
    static let tag = Data("<plist><string>Red</string></plist>".utf8)

    @discardableResult
    static func makeTree(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tools = try self.folder("tools", in: folder)
        let pictures = try self.folder("图片", in: folder)
        _ = try self.folder("empty", in: folder)
        let report = folder.appendingPathComponent("report.txt")
        try Data("body".utf8).write(to: report)
        try setAttribute("com.apple.test.tag", to: tag, at: report)
        let script = tools.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try FileManager.default.createSymbolicLink(atPath: tools.appendingPathComponent("current").path, withDestinationPath: "../report.txt")
        try Data("风景".utf8).write(to: pictures.appendingPathComponent("风景.txt"))
        try Data("junk".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try Data("junk".utf8).write(to: tools.appendingPathComponent(".DS_Store"))
        return folder
    }

    /// What `makeTree` must produce after a round trip: the folder under its
    /// own name, Finder clutter left out.
    static func treeContents(_ name: String) -> [String] {
        [
            name, "\(name)/empty", "\(name)/图片", "\(name)/图片/风景.txt", "\(name)/report.txt",
            "\(name)/tools", "\(name)/tools/current", "\(name)/tools/run.sh",
        ].sorted()
    }

    /// `count` numbered text files spread over `folders` folders. Returns each
    /// file's path below `folder` and its content.
    static func makeManyFiles(in folder: URL, count: Int, folders: Int) throws -> [String: String] {
        var expected: [String: String] = [:]
        for i in 0..<count {
            let directory = i % folders == 0 ? "" : "dir-\(i % folders)/"
            let path = directory + "file-\(i).txt"
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let content = String(repeating: "content \(i)\n", count: 1 + i % 7)
            try Data(content.utf8).write(to: url)
            expected[path] = content
        }
        return expected
    }

    /// Compares a whole extracted tree with what was put in, file by file.
    static func assertTree(
        _ expected: [String: String], in folder: URL, under prefix: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let root = prefix.isEmpty ? folder : folder.appendingPathComponent(prefix)
        var seen: Set<String> = []
        for (path, content) in expected {
            let url = root.appendingPathComponent(path)
            XCTAssertTrue(exists(url), "missing \(path)", file: file, line: line)
            XCTAssertEqual((try? text(at: url)) ?? "", content, path, file: file, line: line)
            seen.insert(path)
        }
        let extra = files(root).filter { !seen.contains($0) }
        XCTAssertTrue(extra.isEmpty, "unexpected files: \(extra.prefix(5))", file: file, line: line)
    }

    /// The bundled 7-Zip is needed for 7z, RAR, creation and editing.
    static func hasSevenZip() -> Bool {
        ProcessInfo.processInfo.environment["MACUNZIP_7ZZ"] != nil
    }

    static func requireSevenZip() throws {
        guard hasSevenZip() else {
            throw XCTSkip("Set MACUNZIP_7ZZ to run the tests that need the 7-Zip engine")
        }
    }
}
