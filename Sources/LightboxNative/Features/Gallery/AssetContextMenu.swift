import AppKit

/// 網格和清單共用選單順序、檔案類型限制與可用的應用程式。各自保留原本的事件接收者。
@MainActor
struct AssetContextMenu {
    enum Action {
        case copy, share, openWith(URL?), quickLook, rename, restore, compare, reveal, toggleTag(String), trash
    }

    let titles: AssetContextMenuTitles
    let compareTitle: String
    let perform: (Action) -> Void

    func append(to menu: NSMenu, url: URL?, tags: [String], deleted: Bool, canReveal: Bool,
                canRename: Bool = true, canQuickLook: Bool = true) {
        func add(_ title: String, _ action: Action, enabled: Bool = true) {
            let item = ClosureMenuItem(title) { perform(action) }
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(titles.copy, .copy, enabled: url != nil)
        add(titles.share, .share, enabled: url != nil)
        let openWith = NSMenuItem(title: titles.openWith, action: nil, keyEquivalent: "")
        openWith.isEnabled = url != nil
        if let url { openWith.submenu = openWithMenu(for: url) }
        menu.addItem(openWith)

        let image = url.map { LightboxAsset.isImageName($0.lastPathComponent) } ?? false
        if !deleted, image, let photoshop = PhotoshopApp.url {
            let item = ClosureMenuItem(titles.openInPhotoshop) { perform(.openWith(photoshop)) }
            let icon = NSWorkspace.shared.icon(forFile: photoshop.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if canQuickLook { add(titles.quickLook, .quickLook, enabled: url != nil) }
        if !deleted, canRename { add(titles.rename, .rename, enabled: url != nil) }
        menu.addItem(.separator())
        if deleted { add(titles.restore, .restore) }
        else { add(compareTitle, .compare, enabled: image) }
        add(titles.showInFinder, .reveal, enabled: canReveal)
        guard !deleted else { return }
        menu.addItem(.separator())
        let tagItem = NSMenuItem()
        tagItem.view = ColorTagMenuView(selectedTags: Set(tags)) { perform(.toggleTag($0)) }
        menu.addItem(tagItem)
        menu.addItem(.separator())
        add(titles.moveToTrash, .trash)
    }

    private func openWithMenu(for url: URL) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let defaultApplicationURL = NSWorkspace.shared.urlForApplication(toOpen: url)
        if let defaultApplicationURL {
            submenu.addItem(applicationMenuItem(defaultApplicationURL, isDefault: true))
            submenu.addItem(.separator())
        }

        let applications = NSWorkspace.shared.urlsForApplications(toOpen: url)
            .filter { applicationURL in
                guard let defaultApplicationURL else { return true }
                return applicationURL.standardizedFileURL.path != defaultApplicationURL.standardizedFileURL.path
            }
            .sorted { lhs, rhs in
                applicationName(for: lhs).localizedStandardCompare(applicationName(for: rhs)) == .orderedAscending
            }

        for applicationURL in applications {
            submenu.addItem(applicationMenuItem(applicationURL, isDefault: false))
        }

        if !applications.isEmpty {
            submenu.addItem(.separator())
        }

        submenu.addItem(ClosureMenuItem(titles.other) { perform(.openWith(nil)) })
        return submenu
    }

    private func applicationMenuItem(_ applicationURL: URL, isDefault: Bool) -> NSMenuItem {
        let title = isDefault
            ? "\(applicationName(for: applicationURL)) (\(titles.defaultApp))"
            : applicationName(for: applicationURL)
        let item = ClosureMenuItem(title) { perform(.openWith(applicationURL)) }
        item.representedObject = applicationURL
        let icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        icon.size = NSSize(width: 18, height: 18)
        item.image = icon
        return item
    }

    private func applicationName(for applicationURL: URL) -> String {
        let displayName = FileManager.default.displayName(atPath: applicationURL.path)
        if displayName.hasSuffix(".app") {
            return String(displayName.dropLast(4))
        }
        return displayName
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func run() { handler() }
}
