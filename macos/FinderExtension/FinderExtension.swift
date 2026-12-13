import AppKit
import Darwin
import FinderSync
import OSLog

@objc(ArchiveDeskFinderExtension)
final class FinderExtension: FIFinderSync {
    private let controller = FIFinderSyncController.default()
    private let archiveExtensions: Set<String> = ["zip", "7z", "rar"]
    private let logger = Logger(subsystem: "local.archivedesk.app", category: "FinderExtension")

    override init() {
        super.init()
        // Resolve the user's home independently of the extension sandbox container.
        guard let path = getpwuid(getuid())?.pointee.pw_dir else { return }
        let homeURL = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        controller.directoryURLs = [
            homeURL.appendingPathComponent("Desktop", isDirectory: true),
            homeURL.appendingPathComponent("Downloads", isDirectory: true),
        ]
        logger.debug("Finder monitored folders set")
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let selection = controller.selectedItemURLs(),
              !selection.isEmpty else { return nil }
        logger.debug("Building menu for \(selection.count) item(s)")
        let menu = NSMenu()
        if selection.allSatisfy(isArchive) {
            if selection.count == 1 {
                add("用 Archive Desk 打开", action: #selector(openArchive), to: menu)
            }
            add("解压到当前位置", action: #selector(extractHere), to: menu)
            add("解压到同名文件夹", action: #selector(extractFolder), to: menu)
        } else {
            add("用 Archive Desk 压缩为 ZIP", action: #selector(createZip), to: menu)
        }
        return menu
    }

    private func isArchive(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && archiveExtensions.contains(url.pathExtension.lowercased())
    }

    private func add(_ title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func openArchive() {
        performService("Archive Desk · 浏览压缩包")
    }

    @objc private func extractHere() {
        performService("Archive Desk · 解压到当前位置")
    }

    @objc private func extractFolder() {
        performService("Archive Desk · 解压到同名文件夹")
    }

    @objc private func createZip() {
        performService("Archive Desk · 压缩为 ZIP")
    }

    private func performService(_ name: String) {
        guard let selection = controller.selectedItemURLs(), !selection.isEmpty else {
            logger.error("Finder did not supply a selection for the action")
            return
        }
        logger.debug("Invoking archive service: \(name, privacy: .public)")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        guard pasteboard.writeObjects(selection.map { $0 as NSURL }),
              NSPerformService(name, pasteboard) else {
            logger.error("Could not invoke archive service: \(name, privacy: .public)")
            return
        }
    }
}
