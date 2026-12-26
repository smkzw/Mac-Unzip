import ArchiveKit
import Foundation

@MainActor
struct WorkspaceTab: Identifiable {
    enum Content {
        case home
        case folder(LocalBrowserSession)
        case archive(DocumentSession)
    }
    let id: UUID
    let content: Content
    init(_ content: Content = .home) {
        self.content = content
        switch content {
        case .home: id = UUID()
        case .folder(let session): id = session.id
        case .archive(let session): id = session.id
        }
    }
    var archive: DocumentSession? { if case .archive(let value) = content { value } else { nil } }
    var browser: LocalBrowserSession? { if case .folder(let value) = content { value } else { nil } }
    var isHome: Bool { if case .home = content { true } else { false } }
    var title: String { archive?.name ?? browser?.directory.lastPathComponent ?? L("起始页") }
    var iconSymbol: String { isHome ? "house" : browser != nil ? "folder" : "doc.zipper" }
    var isEncryptedArchive: Bool { archive?.info?.needsPassword == true || archive?.lock != nil }
    var isBusy: Bool { archive?.busy == true || browser?.phase == .loading }
    var progress: Double? { archive?.activity?.progress }
    var protectsClose: Bool { archive?.protectsClose == true }
}
