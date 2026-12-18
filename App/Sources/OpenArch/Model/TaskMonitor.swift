import AppKit
import Observation
import OpenArchCore
import OpenArchLocalization

/// What the Task-Manager window lists: Chrome's tasks (OACTaskManager), one
/// row per process, with OpenArch's names for its tabs. Chrome measures only
/// while the window is open.
@MainActor @Observable
final class TaskMonitor {
    static let shared = TaskMonitor()

    /// One of Chrome's tasks at a refresh (OACTask).
    struct TaskInfo {
        var id: Int64
        /// The task it belongs to (a frame's page); its own id for none.
        var root: Int64
        var kind: OACTaskKind
        var title: String
        var pid: Int32
        /// Percent of one core; nil before the first measurement.
        var cpu: Double?
        var memory: Int64?
        var network: Int64
        var canEnd: Bool

        init(id: Int64, root: Int64? = nil, kind: OACTaskKind, title: String, pid: Int32, cpu: Double? = nil,
             memory: Int64? = nil, network: Int64 = 0, canEnd: Bool = true) {
            self.id = id
            self.root = root ?? id
            self.kind = kind
            self.title = title
            self.pid = pid
            self.cpu = cpu
            self.memory = memory
            self.network = network
            self.canEnd = canEnd
        }

        init(_ task: OACTask) {
            self.init(id: task.identifier, root: task.rootIdentifier, kind: task.kind, title: task.title,
                      pid: task.processID, cpu: task.cpuPercent < 0 ? nil : task.cpuPercent,
                      memory: task.memoryBytes < 0 ? nil : task.memoryBytes, network: task.networkBytesPerSecond,
                      canEnd: task.canEnd)
        }

        /// A frame or worker of another task.
        var isPart: Bool { root != id }
    }

    /// One process: what runs in it and what it takes.
    struct Row: Identifiable {
        /// The process id; a task without a process yet has a row of its own.
        let id: Int64
        /// The task the process is ended by.
        var taskID: Int64
        var kind: OACTaskKind
        /// A frame of a page, in a process of its own.
        var isFrame = false
        var title: String
        /// Where it belongs and what else runs in the process.
        var detail = ""
        /// The tab to go to: the row's own, or the one its frame is in.
        var item: Item?
        /// Every tab whose page runs in the process.
        var tabs: [Item] = []
        var cpu: Double?
        var memory: Int64?
        var network: Int64 = 0
        var canEnd = false
        /// Its place in Chrome's order, which keeps equal rows still.
        var order = 0

        var symbol: String {
            switch kind {
            case .browser: "macwindow"
            case .GPU: "display"
            case .utility: "gearshape"
            case .page: isFrame ? "rectangle.inset.filled" : "globe"
            case .extension: "puzzlepiece.extension"
            case .worker: "gearshape.2"
            default: "app.dashed"
            }
        }
    }

    enum Column: String {
        case name, cpu, memory, network
    }

    private(set) var rows: [Row] = []
    private(set) var isRunning = false
    /// The first values are in (CPU needs two refreshes).
    private(set) var hasMeasured = false
    var sortColumn = Column.cpu
    /// Largest first for the numbers, A to Z for names.
    var sortReversed = false

    @ObservationIgnored private weak var app: AppDelegate?

    /// The rows in the order the window shows them.
    var sortedRows: [Row] {
        Self.sorted(rows, by: sortColumn, reversed: sortReversed)
    }

    /// CPU and memory of everything listed.
    var totalCPU: Double { rows.reduce(0) { $0 + ($1.cpu ?? 0) } }
    var totalMemory: Int64 { rows.reduce(0) { $0 + ($1.memory ?? 0) } }

    func start(app: AppDelegate) {
        self.app = app
        guard !isRunning else { return }
        isRunning = true
        OACTaskManager.start { tasks in
            MainActor.assumeIsolated { TaskMonitor.shared.update(tasks.map(TaskInfo.init)) }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        OACTaskManager.stop()
        rows = []
        hasMeasured = false
    }

    private func update(_ tasks: [TaskInfo]) {
        guard isRunning else { return }
        rows = Self.rows(from: tasks, tabs: tabsByTask()) { [weak app] item in
            app?.library.space(containing: item)?.name
        }
        if tasks.contains(where: { $0.cpu != nil }) { hasMeasured = true }
    }

    /// Chrome's task of every tab that has a page.
    private func tabsByTask() -> [Int64: Item] {
        var tabs: [Int64: Item] = [:]
        for tab in app?.browsers.flatMap(\.allTabs) ?? [] {
            guard let pane = tab.pane as? OACPane else { continue }
            let task = pane.taskIdentifier
            if task >= 0 { tabs[task] = tab }
        }
        return tabs
    }

    // MARK: Rows

    /// One row per process from Chrome's tasks, which come with the tasks of
    /// a process next to each other. |tabs| are OpenArch's tabs by task,
    /// |spaceName| the space a tab is in.
    static func rows(from tasks: [TaskInfo], tabs: [Int64: Item], spaceName: (Item) -> String? = { _ in nil }) -> [Row] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var keys: [Int64] = []
        var groups: [Int64: [TaskInfo]] = [:]
        for task in tasks {
            // Tasks whose process has not started yet share no row.
            let key = task.pid > 0 ? Int64(task.pid) : -task.id - 1
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(task)
        }
        func name(_ task: TaskInfo) -> String {
            if let tab = tabs[task.id] { return tab.displayTitle }
            return task.kind == .browser ? "OpenArch" : task.title
        }
        return keys.enumerated().map { order, key in
            let group = groups[key] ?? []
            // The row is named after a tab of OpenArch's if one runs here,
            // else after the first task that is no part of another.
            let main = group.first { tabs[$0.id] != nil } ?? group.first { !$0.isPart } ?? group[0]
            var row = Row(id: key, taskID: main.id, kind: main.kind, title: name(main))
            row.order = order
            row.isFrame = main.isPart && main.kind == .page
            row.tabs = group.compactMap { tabs[$0.id] }
            row.cpu = main.cpu
            row.memory = main.memory
            row.network = group.reduce(0) { $0 + $1.network }
            row.canEnd = group.allSatisfy(\.canEnd)

            // The pages its frames and workers belong to, when they run elsewhere.
            var owners: [String] = []
            var ownerTab: Item?
            for task in group where task.isPart {
                guard let owner = byID[task.root], !group.contains(where: { $0.id == owner.id }) else { continue }
                let title = name(owner)
                if !owners.contains(title) { owners.append(title) }
                if ownerTab == nil { ownerTab = tabs[owner.id] }
            }
            row.item = tabs[main.id] ?? ownerTab

            var parts: [String] = []
            if let tab = tabs[main.id], let space = spaceName(tab) { parts.append(space) }
            if !owners.isEmpty {
                let shown = owners.prefix(3).map { L("„%@“", $0) }.joined(separator: ", ")
                parts.append(owners.count > 3 ? L("in %@ und %lld weiteren", shown, owners.count - 3) : L("in %@", shown))
            }
            // What else runs in the process, each name once.
            var others: [String] = []
            for task in group where task.id != main.id {
                let title = name(task)
                if title != row.title, !others.contains(title) { others.append(title) }
            }
            parts += others.prefix(3)
            if others.count > 3 { parts.append(L("%lld weitere", others.count - 3)) }
            row.detail = parts.joined(separator: " · ")
            return row
        }
    }

    static func sorted(_ rows: [Row], by column: Column, reversed: Bool) -> [Row] {
        func descending<Value: Comparable>(_ value: (Row) -> Value) -> [Row] {
            rows.sorted { a, b in
                let x = value(a), y = value(b)
                if x == y { return a.order < b.order }
                return reversed ? x < y : x > y
            }
        }
        switch column {
        case .cpu: return descending { $0.cpu ?? -1 }
        case .memory: return descending { $0.memory ?? -1 }
        case .network: return descending(\.network)
        case .name:
            return rows.sorted { a, b in
                let result = a.title.localizedStandardCompare(b.title)
                if result == .orderedSame { return a.order < b.order }
                return (result == .orderedAscending) != reversed
            }
        }
    }

    // MARK: Actions

    /// Shows the row's tab: its own, or the one its frame is in.
    func show(_ row: Row) {
        guard let app, let item = row.item else { return }
        // A private or separate window's tab is shown there.
        let browser = app.browsers.first { browser in browser.isStandalone && browser.allTabs.contains { $0 === item } }
            ?? app.mainBrowser
        guard let browser, browser.allTabs.contains(where: { $0 === item }) else { return }
        browser.showWindow(nil)
        browser.select(item)
    }

    /// Ends the row's process. A tab whose page ran in it sleeps, so it
    /// loads again when it is shown; one on screen stays, with a way back.
    @discardableResult
    func end(_ row: Row) -> Bool {
        guard row.canEnd, OACTaskManager.endTask(row.taskID) else { return false }
        for browser in app?.browsers ?? [] {
            for tab in row.tabs where tab.pane?.delegate === browser {
                if browser.visibleTabs.contains(where: { $0 === tab }) {
                    browser.showToast(L("Die Seite wurde beendet"), symbol: "xmark.circle.fill",
                                      action: ToastAction(title: L("Neu laden")) { [weak tab] in tab?.pane?.reload() })
                } else {
                    browser.sleep(tab)
                }
            }
        }
        rows.removeAll { $0.id == row.id }
        return true
    }
}
