import AppKit
import ArchiveKit
import SwiftUI

/// Shared context menu builder for List rows, Icon Grid cards, Blank areas, and SwiftUI surfaces.
/// Guarantees clean separator hygiene, pure `Space` key equivalent for Quick Look, and strict
/// hiding of extract/open/preview actions for unsafe paths and external symlinks.
@MainActor
enum ArchiveContextMenuBuilder {
    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func appendSeparatorIfNeeded(to menu: NSMenu) {
        guard let last = menu.items.last, !last.isSeparatorItem else { return }
        menu.addItem(.separator())
    }

    static func trimTrailingSeparators(from menu: NSMenu) {
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }

    private static func actionItem(
        _ title: String,
        symbol: String? = nil,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        state: NSControl.StateValue = .off,
        isEnabled: Bool = true,
        handler: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = ActionMenuItem(title: title, keyEquivalent: keyEquivalent, handler: handler)
        item.keyEquivalentModifierMask = modifiers
        item.state = state
        item.isEnabled = isEnabled
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }

    static func sortTitle(for key: SortRule.Key) -> String {
        switch key {
        case .name: L("名称")
        case .size: L("大小")
        case .modified: L("修改日期")
        case .kind: L("种类")
        }
    }

    static func itemMenu(
        for session: DocumentSession,
        ids: [Int],
        onRetryThumbnail: (() -> Void)? = nil
    ) -> NSMenu? {
        guard !ids.isEmpty, let tree = session.tree else { return nil }
        let singleNode = ids.count == 1 ? tree.node(ids[0]) : nil
        let openAction = session.resolveOpenAction(for: ids)
        let idSet = Set(ids)
        let canExtract = session.canOperate && session.hasExtractableItems(in: idSet)
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Group 1: Open / Preview / Add-to-folder / Thumbnail Retry
        if case .enterFolder = openAction {
            menu.addItem(actionItem(L("打开"), symbol: "folder") {
                session.openItems(ids)
            })
            if ids.count == 1, session.canEdit {
                let folderID = ids[0]
                menu.addItem(actionItem(L("添加文件到此文件夹…"), symbol: "folder.badge.plus") {
                    session.chooseFilesToAdd(to: folderID)
                })
            }
        } else if openAction != .none {
            let isNestedArchive = ids.count == 1 && ArchiveFileTypes.isArchive(path: singleNode?.path ?? "")
            menu.addItem(actionItem(isNestedArchive ? L("打开") : L("打开（临时副本）"), symbol: "arrow.up.forward.app") {
                session.openItems(ids)
            })
            menu.addItem(actionItem(L("快速查看"), symbol: "eye", keyEquivalent: " ", modifiers: []) {
                session.quickLook(ids)
            })
        }

        if let onRetryThumbnail {
            menu.addItem(actionItem(L("重新加载缩略图"), symbol: "arrow.clockwise") {
                onRetryThumbnail()
            })
        }

        // Group 2: Extraction (strictly hidden when selection has no extractable items)
        if canExtract {
            appendSeparatorIfNeeded(to: menu)
            menu.addItem(actionItem(
                L("快速解压到原目录"),
                symbol: "bolt",
                keyEquivalent: "e",
                modifiers: [.command, .option]
            ) {
                session.extractSelectionBesideArchive(idSet)
            })
            menu.addItem(actionItem(
                ids.count > 1 ? L("解压选中项到…") : L("解压到…"),
                symbol: "arrow.down.circle"
            ) {
                session.extractSelectionElsewhere(idSet)
            })
        }

        // Group 3: Editing
        if session.canDelete(ids) {
            appendSeparatorIfNeeded(to: menu)
            if ids.count == 1, session.canRename(ids[0]), singleNode?.isExternalSymlink != true {
                let targetID = ids[0]
                menu.addItem(actionItem(L("重新命名…"), symbol: "pencil") {
                    session.askRename(targetID)
                })
            }
            menu.addItem(actionItem(L("从压缩包移除…"), symbol: "trash") {
                session.delete(ids)
            })
        }

        // Group 4: Copy
        appendSeparatorIfNeeded(to: menu)
        if ids.count == 1, let entry = session.entry(ids[0]), entry.isSymlink, let target = entry.linkTarget, !target.isEmpty {
            menu.addItem(actionItem(L("拷贝链接目标"), symbol: "link") {
                copyToPasteboard(target)
            })
        }
        let paths = ids.compactMap { tree.node($0)?.path }
        if !paths.isEmpty {
            menu.addItem(actionItem(L("拷贝包内路径"), symbol: "doc.on.doc") {
                copyToPasteboard(paths.joined(separator: "\n"))
            })
        }
        let names = ids.compactMap { tree.node($0)?.name }
        if !names.isEmpty {
            menu.addItem(actionItem(L("拷贝项目名称"), symbol: "textformat") {
                copyToPasteboard(names.joined(separator: "\n"))
            })
        }

        trimTrailingSeparators(from: menu)
        return menu.items.isEmpty ? nil : menu
    }

    static func blankMenu(for session: DocumentSession, model: AppModel) -> NSMenu? {
        guard session.phase == .ready, session.lock == nil else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false

        if session.canOperate {
            menu.addItem(actionItem(L("全部解压到…"), symbol: "arrow.down.circle") {
                model.extract(session, scope: .all, askingWhere: true)
            })
            menu.addItem(actionItem(L("快速解压到原目录"), symbol: "bolt") {
                session.extract(scope: .all, to: .besideArchive)
            })
        }
        if session.canEdit {
            let currentFolder = session.folder
            menu.addItem(actionItem(L("添加文件到此文件夹…"), symbol: "folder.badge.plus") {
                session.chooseFilesToAdd(to: currentFolder)
            })
        }

        appendSeparatorIfNeeded(to: menu)

        let sortItem = NSMenuItem(title: L("排序方式"), action: nil, keyEquivalent: "")
        sortItem.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
        let sortSubmenu = NSMenu()
        sortSubmenu.autoenablesItems = false
        for key in SortRule.Key.allCases {
            sortSubmenu.addItem(actionItem(
                sortTitle(for: key),
                state: session.sort.key == key ? .on : .off
            ) {
                session.sort = SortRule(key: key, ascending: session.sort.ascending)
            })
        }
        sortSubmenu.addItem(.separator())
        sortSubmenu.addItem(actionItem(L("升序"), state: session.sort.ascending ? .on : .off) {
            session.sort = SortRule(key: session.sort.key, ascending: true)
        })
        sortSubmenu.addItem(actionItem(L("降序"), state: session.sort.ascending ? .off : .on) {
            session.sort = SortRule(key: session.sort.key, ascending: false)
        })
        sortItem.submenu = sortSubmenu
        menu.addItem(sortItem)

        menu.addItem(actionItem(
            L("显示系统文件"),
            state: model.hideSystemJunkInBrowser ? .off : .on
        ) {
            model.hideSystemJunkInBrowser.toggle()
        })
        menu.addItem(actionItem(
            L("全选"),
            symbol: "checkmark.square",
            isEnabled: !session.rows.isEmpty
        ) {
            session.selectAll()
        })

        appendSeparatorIfNeeded(to: menu)
        menu.addItem(actionItem(L("在 Finder 中显示压缩包"), symbol: "folder") {
            model.reveal(session.url)
        })
        menu.addItem(actionItem(L("拷贝压缩包路径"), symbol: "doc.on.doc") {
            copyToPasteboard(session.url.path)
        })

        trimTrailingSeparators(from: menu)
        return menu.items.isEmpty ? nil : menu
    }

    @MainActor
    private final class ActionMenuItem: NSMenuItem {
        private let handler: @MainActor () -> Void

        init(title: String, keyEquivalent: String, handler: @escaping @MainActor () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
            target = self
        }

        required init(coder: NSCoder) { fatalError("unused") }

        @objc private func invoke() { handler() }
    }
}

/// Reusable SwiftUI context menu matching `ArchiveContextMenuBuilder.blankMenu` for empty/filtered browse states.
struct ArchiveBlankContextMenuContent: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession

    var body: some View {
        if session.canOperate {
            Button(L("全部解压到…")) { model.extract(session, scope: .all, askingWhere: true) }
            Button(L("快速解压到原目录")) { session.extract(scope: .all, to: .besideArchive) }
        }
        if session.canEdit {
            Button(L("添加文件到此文件夹…")) { session.chooseFilesToAdd(to: session.folder) }
        }
        if session.canOperate || session.canEdit {
            Divider()
        }
        Menu(L("排序方式")) {
            ForEach(SortRule.Key.allCases, id: \.rawValue) { key in
                Button {
                    session.sort = SortRule(key: key, ascending: session.sort.ascending)
                } label: {
                    if session.sort.key == key {
                        Label(ArchiveContextMenuBuilder.sortTitle(for: key), systemImage: "checkmark")
                    } else {
                        Text(ArchiveContextMenuBuilder.sortTitle(for: key))
                    }
                }
            }
            Divider()
            Button {
                session.sort = SortRule(key: session.sort.key, ascending: true)
            } label: {
                if session.sort.ascending { Label(L("升序"), systemImage: "checkmark") } else { Text(L("升序")) }
            }
            Button {
                session.sort = SortRule(key: session.sort.key, ascending: false)
            } label: {
                if !session.sort.ascending { Label(L("降序"), systemImage: "checkmark") } else { Text(L("降序")) }
            }
        }
        Toggle(L("显示系统文件"), isOn: Binding(
            get: { !model.hideSystemJunkInBrowser },
            set: { model.hideSystemJunkInBrowser = !$0 }
        ))
        Button(L("全选")) { session.selectAll() }
            .disabled(session.rows.isEmpty)
        Divider()
        Button(L("在 Finder 中显示压缩包")) { model.reveal(session.url) }
        Button(L("拷贝压缩包路径")) { ArchiveContextMenuBuilder.copyToPasteboard(session.url.path) }
    }
}
