import ArchiveKit
import UniformTypeIdentifiers
import XCTest
@testable import MacUnzip

/// What Finder offers the app for. A type identifier that nobody declares
/// matches nothing: the app had one since before 2.0, and `.gz` files were
/// never offered to it.
final class FileTypeTests: XCTestCase {
    private typealias Plist = [String: Any]

    private var app: Plist { Bundle.main.infoDictionary ?? [:] }

    private var documentTypes: [String] {
        strings((app["CFBundleDocumentTypes"] as? [Plist]) ?? [], "LSItemContentTypes")
    }

    private var quickLookTypes: [String] {
        let plugins = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns")
        let urls = (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.pathExtension == "appex" {
            let info = plist(url.appendingPathComponent("Contents/Info.plist"))
            let extension_ = info["NSExtension"] as? Plist
            if extension_?["NSExtensionPointIdentifier"] as? String == "com.apple.quicklook.preview" {
                let attributes = extension_?["NSExtensionAttributes"] as? Plist
                return strings((attributes?["QLSupportedContentTypes"] as? [Any]) ?? [])
            }
        }
        return []
    }

    /// Every identifier the app or one of its extensions names.
    private var named: [String] {
        var all = documentTypes + quickLookTypes
        all += strings((app["NSServices"] as? [Plist]) ?? [], "NSSendFileTypes")
        return all
    }

    /// Extension → identifier, for the types the app declares itself. The
    /// system does not know those until the app has been registered, which a
    /// test host straight out of the build has not been.
    private var exported: [String: String] {
        var tags: [String: String] = [:]
        for declaration in (app["UTExportedTypeDeclarations"] as? [Plist]) ?? [] {
            guard let identifier = declaration["UTTypeIdentifier"] as? String else { continue }
            let specification = declaration["UTTypeTagSpecification"] as? Plist
            for tag in strings((specification?["public.filename-extension"] as? [Any]) ?? []) {
                tags[tag.lowercased()] = identifier
            }
        }
        return tags
    }

    private func plist(_ url: URL) -> Plist {
        let data = (try? Data(contentsOf: url)) ?? Data()
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? Plist ?? [:]
    }

    private func strings(_ values: [Any]) -> [String] {
        values.compactMap { $0 as? String }
    }

    private func strings(_ dictionaries: [Plist], _ key: String) -> [String] {
        dictionaries.flatMap { strings(($0[key] as? [Any]) ?? []) }
    }

    func testEveryFileTypeTheAppNamesExists() {
        let declaredHere = Set(exported.values)
        // A type another installed app declares passes here and fails on a
        // clean machine, which is what the build server is for.
        let unknown = Set(named).filter { !declaredHere.contains($0) && UTType($0) == nil }
        XCTAssertEqual(unknown.sorted(), [])
    }

    func testEveryExtensionTheEngineNamesLeadsToTheApp() {
        let claimed = Set(documentTypes)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macunzip-types-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var notLed: [String] = []
        for suffix in ArchiveKit.Naming.fileExtensions {
            let url = folder.appendingPathComponent("sample\(suffix)")
            try? Data().write(to: url)
            // What the system calls a file of that name: `sample.tar.gz` is not
            // a file with the extension "tar.gz".
            let named = (try? url.resourceValues(forKeys: [.typeIdentifierKey]))?.typeIdentifier ?? ""
            let last = String(suffix.split(separator: ".").last ?? "")
            guard let type = UTType(named) ?? UTType(filenameExtension: last) else {
                notLed.append(suffix)
                continue
            }
            let identifier = type.isDynamic ? (exported[last] ?? named) : type.identifier
            let leads = claimed.contains(identifier) || claimed.contains { UTType($0)?.isSupertype(of: type) == true }
            if !leads { notLed.append("\(suffix) → \(identifier)") }
        }
        XCTAssertFalse(ArchiveKit.Naming.fileExtensions.isEmpty)
        XCTAssertEqual(notLed, [])
    }

    func testTheQuickLookExtensionOnlyNamesWhatTheAppOpens() {
        XCTAssertFalse(quickLookTypes.isEmpty)
        XCTAssertTrue(Set(documentTypes).isSuperset(of: Set(quickLookTypes)))
    }

    /// 1.3.1 shipped the app's name and its Finder service in both languages.
    /// The rewrite dropped the two files and the app was "MacUnzip" in the
    /// Dock on a Chinese Mac, with a Chinese line in the Finder menu on an
    /// English one.
    func testTheAppsNameAndItsFinderServiceAreTranslated() {
        let expected = [("en", "MacUnzip", "Open with MacUnzip"), ("zh-Hans", "Mac 解霸", "用 Mac 解霸 打开")]
        for (language, name, service) in expected {
            guard let path = Bundle.main.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: language),
                  let strings = NSDictionary(contentsOfFile: path) as? [String: String] else {
                XCTFail("the app has no InfoPlist.strings for \(language)")
                continue
            }
            XCTAssertEqual(strings["CFBundleDisplayName"], name, language)
            XCTAssertEqual(strings["CFBundleName"], name, language)
            XCTAssertEqual(strings["NSServices.0.NSMenuItem.default"], service, language)
        }
    }

    func testDefaultAppFormatLabelsAreReadableAndUnique() {
        let labels = ArchiveFileTypes.contentTypes.map(ArchiveFileTypes.formatLabel(for:))
        XCTAssertEqual(labels.count, ArchiveFileTypes.contentTypes.count)
        for label in labels {
            XCTAssertFalse(label.isEmpty)
            XCTAssertFalse(label.hasPrefix("dyn."), "unexpected dynamic identifier label: \(label)")
        }
        XCTAssertEqual(Set(labels).count, labels.count, "duplicate format chip labels: \(labels)")
    }
}
