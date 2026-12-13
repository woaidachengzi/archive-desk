import AppKit
import UniformTypeIdentifiers

struct ArchiveItem: Decodable {
    let path: String
    let size: UInt64
    let kind: String
}

struct CommandError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum Engine {
    static func run(_ command: String, _ arguments: [String]) throws -> Data {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "archive-core") else {
            throw CommandError(message: "应用缺少归档组件，请重新构建应用。")
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = [command] + arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(message: detail.isEmpty ? "归档操作中断，请检查文件后重试。" : detail)
        }
        return data
    }
}

final class ArchiveWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let location = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "打开 ZIP、7z 或 RAR，查看包内文件")
    private let up = NSButton(title: "上一级", target: nil, action: nil)
    private let extractSelected = NSButton(title: "解压所选", target: nil, action: nil)
    private let extractAll = NSButton(title: "全部解压", target: nil, action: nil)
    private var archive: URL?
    private var entries: [ArchiveItem] = []
    private var folder = ""
    private var rows: [ArchiveItem] = []
    private var busy = false
    private let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.title = "Archive Desk"
        window.minSize = NSSize(width: 560, height: 360)
        window.center()
        build(in: window)
        updateControls()
    }

    required init?(coder: NSCoder) { nil }

    private func build(in window: NSWindow) {
        guard let content = window.contentView else { return }
        let open = NSButton(title: "打开压缩包…", target: self, action: #selector(openPanel))
        up.target = self
        up.action = #selector(upLevel)
        extractSelected.target = self
        extractSelected.action = #selector(extractSelection)
        extractAll.target = self
        extractAll.action = #selector(extractEverything)
        extractAll.bezelColor = .controlAccentColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [open, up, spacer, extractSelected, extractAll])
        controls.spacing = 10
        location.font = .systemFont(ofSize: 13, weight: .semibold)
        location.lineBreakMode = .byTruncatingMiddle
        location.stringValue = "压缩包内容"
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        for (id, title, width) in [("name", "名称", 460.0), ("kind", "类型", 100.0), ("size", "大小", 96.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = id == "name" ? 180 : 70
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
            table.addTableColumn(column)
        }
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(enterFolder)
        table.setAccessibilityLabel("压缩包文件列表")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        let stack = NSStackView(views: [controls, location, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor),
            location.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @objc func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["zip", "7z", "rar"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    func open(_ url: URL) {
        archive = url
        entries = []
        folder = ""
        window?.title = url.lastPathComponent
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        busy = true
        refresh()
        status.stringValue = "正在读取压缩包…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                let contents = try Engine.run("list", [url.path])
                return try JSONDecoder().decode([ArchiveItem].self, from: contents)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.archive == url else { return }
                self.busy = false
                switch result {
                case .success(let items):
                    self.entries = items
                    self.refresh()
                case .failure(let error):
                    self.archive = nil
                    self.refresh()
                    self.status.stringValue = "读取失败。请选择其他压缩包，或检查文件后重试。"
                    present(error, title: "无法打开压缩包", window: self.window)
                }
            }
        }
    }

    private func refresh() {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var children: [String: ArchiveItem] = [:]
        for item in entries where item.path.hasPrefix(prefix) && item.path != folder {
            let suffix = item.path.dropFirst(prefix.count)
            guard let name = suffix.split(separator: "/", maxSplits: 1).first else { continue }
            let path = prefix + name
            if suffix.contains("/") {
                children[path] = ArchiveItem(path: path, size: 0, kind: "directory")
            } else if children[path] == nil || item.kind == "directory" {
                children[path] = item
            }
        }
        rows = children.values.sorted { left, right in
            let leftFolder = left.kind == "directory"
            let rightFolder = right.kind == "directory"
            if leftFolder != rightFolder { return leftFolder }
            return left.path.localizedStandardCompare(right.path) == .orderedAscending
        }
        location.stringValue = folder.isEmpty ? "压缩包内容" : folder.replacingOccurrences(of: "/", with: "  ›  ")
        table.deselectAll(nil)
        table.reloadData()
        if archive == nil {
            status.stringValue = "打开 ZIP、7z 或 RAR，查看包内文件"
        } else {
            status.stringValue = rows.isEmpty ? "当前目录没有文件" : "\(rows.count) 个项目"
        }
        updateControls()
    }

    private func updateControls() {
        up.isEnabled = !busy && !folder.isEmpty
        extractAll.isEnabled = !busy && archive != nil
        extractSelected.isEnabled = !busy && selectedRows.contains { $0.kind != "unsupported" }
    }

    private var selectedRows: [ArchiveItem] {
        table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
    }

    @objc private func enterFolder() {
        let index = table.clickedRow
        guard rows.indices.contains(index), rows[index].kind == "directory" else { return }
        folder = rows[index].path
        refresh()
    }

    @objc private func upLevel() {
        folder = folder.split(separator: "/").dropLast().joined(separator: "/")
        refresh()
    }

    @objc private func extractSelection() {
        chooseDestination(paths: selectedRows.filter { $0.kind != "unsupported" }.map(\.path))
    }

    @objc private func extractEverything() { chooseDestination(paths: []) }

    private func chooseDestination(paths: [String]) {
        guard let archive, let window else { return }
        let panel = NSOpenPanel()
        panel.message = "选择解压到的文件夹"
        panel.prompt = "解压"
        panel.directoryURL = archive.deletingLastPathComponent()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url, let self else { return }
            self.busy = true
            self.updateControls()
            self.status.stringValue = "正在解压…"
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try Engine.run("extract-to", [archive.path, destination.path] + paths) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.archive == archive else { return }
                    self.busy = false
                    self.updateControls()
                    switch result {
                    case .success:
                        self.status.stringValue = "已解压到 \(destination.lastPathComponent)"
                    case .failure(let error):
                        self.status.stringValue = "解压失败"
                        present(error, title: "无法解压", window: self.window)
                    }
                }
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateControls() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column else { return nil }
        let item = rows[row]
        switch column.identifier.rawValue {
        case "name":
            let name = item.path.split(separator: "/").last.map(String.init) ?? item.path
            let symbol = item.kind == "directory" ? "folder" : "doc"
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = item.kind == "directory" ? .controlAccentColor : .secondaryLabelColor
            icon.setContentHuggingPriority(.required, for: .horizontal)
            let label = NSTextField(labelWithString: name)
            label.lineBreakMode = .byTruncatingMiddle
            let cell = NSStackView(views: [icon, label])
            cell.spacing = 8
            return cell
        case "kind":
            let text = item.kind == "directory" ? "文件夹" : (item.kind == "file" ? "文件" : "特殊条目")
            return NSTextField(labelWithString: text)
        default:
            let size = Int64(clamping: item.size)
            return NSTextField(labelWithString: item.kind == "file" ? sizeFormatter.string(fromByteCount: size) : "—")
        }
    }
}

func present(_ error: Error, title: String, window: NSWindow? = nil) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "好")
    if let window, window.isVisible {
        alert.beginSheetModal(for: window)
    } else {
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private lazy var browser: ArchiveWindow = {
        let controller = ArchiveWindow()
        controller.window?.delegate = self
        return controller
    }()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 Archive Desk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        let open = NSMenuItem(title: "打开压缩包…", action: #selector(ArchiveWindow.openPanel), keyEquivalent: "o")
        open.target = browser
        fileMenu.addItem(open)
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)
        NSApp.mainMenu = menu
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showBrowser()
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showBrowser() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { showBrowser(archive: url) }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private func showBrowser(archive url: URL? = nil) {
        NSApp.setActivationPolicy(.regular)
        if let url {
            browser.open(url)
        } else {
            browser.showWindow(nil)
            browser.window?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func archiveAction(_ pasteboard: NSPasteboard, userData: String?, error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let action = userData, ["open", "extract-here", "extract-folder", "zip"].contains(action),
              let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            errorPointer.pointee = "请在访达中重新选择文件。"
            return
        }
        if action == "open" {
            guard urls.count == 1, let url = urls.first else {
                errorPointer.pointee = "请选择一个压缩包。"
                return
            }
            showBrowser(archive: url)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                if action == "zip" {
                    _ = try Engine.run(action, urls.map(\.path))
                } else {
                    for url in urls { _ = try Engine.run(action, [url.path]) }
                }
            } catch {
                DispatchQueue.main.async { present(error, title: action == "zip" ? "无法压缩" : "无法解压") }
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
