public enum ArchiveSecurityError: Error, Equatable, Sendable {
    case absolutePath
    case parentTraversal
    case emptyComponent
    case controlCharacter
    case componentTooLong
}

/// Validates only the structural form of an archive member path.
///
/// Filesystem publication must independently enforce descriptor-rooted
/// containment and link safety after extraction.
///
/// A leading `-` is not rejected: it is a legal file name, and no name is ever
/// handed to an external tool where it could pass for a switch (they follow `--`
/// or sit in a list file).
public struct ArchivePathPolicy: Sendable {
    public init() {}

    public func validate(_ path: String) throws {
        if path.hasPrefix("/") {
            throw ArchiveSecurityError.absolutePath
        }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) {
            throw ArchiveSecurityError.controlCharacter
        }

        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains(where: \.isEmpty) {
            throw ArchiveSecurityError.emptyComponent
        }
        if components.contains("..") {
            throw ArchiveSecurityError.parentTraversal
        }
        if components.contains(".") {
            throw ArchiveSecurityError.emptyComponent
        }
        if components.contains(where: { $0.unicodeScalars.count > 255 }) {
            // macOS (APFS) limits a name component to 255 Unicode scalars,
            // not 255 bytes — a byte-based check falsely rejects legal long
            // CJK filenames (e.g. 110 Chinese characters = 330 bytes).
            throw ArchiveSecurityError.componentTooLong
        }
    }
}
