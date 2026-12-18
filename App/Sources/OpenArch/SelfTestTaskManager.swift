import AppKit
import OpenArchCore
import OpenArchLocalization
import SwiftUI

/// Checks for the Task-Manager window: its rows from Chrome's tasks, the
/// tab a frame belongs to, and ending a process.
/// `--selftest --task-manager-test` runs only these.
extension SelfTest {
    func taskManagerTest(then done: @escaping () -> Void) {
        taskRowsTest()
        guard let app = NSApp.delegate as? AppDelegate, let shown = browser.state.activeItem else {
            expect(false, "a tab is shown before the Task-Manager opens")
            return done()
        }
        // A page with a frame from another site, which Chrome gives a
        // process of its own, and a tab in the background to end.
        let framed = browser.openInNewTab("https://example.com/?framed", select: false)
        let background = browser.openInNewTab("https://example.org/?background", select: false)
        browser.loadInBackground(framed)
        browser.loadInBackground(background)
        after(4) {
            framed.pane?.executeJavaScript("""
                document.body.appendChild(Object.assign(document.createElement('iframe'), {src: 'https://example.net/'}))
                """)
            app.showTaskManager(nil)
            let monitor = TaskMonitor.shared
            let window = TaskManagerWindowController.shared.window
            self.expect(window?.isVisible == true && monitor.isRunning, "Fenster › Task-Manager opens its window and starts measuring")
            @MainActor func row(of tab: Item) -> TaskMonitor.Row? { monitor.rows.first { row in row.tabs.contains { $0 === tab } } }
            @MainActor func frameRow() -> TaskMonitor.Row? { monitor.rows.first { $0.isFrame && $0.item === framed } }
            self.eventually({ row(of: shown)?.cpu != nil && (row(of: shown)?.memory ?? 0) > 0 && frameRow() != nil },
                            timeout: 12) { _ in
                let own = row(of: shown)
                self.expect(own?.title == shown.displayTitle && own?.cpu != nil && (own?.memory ?? 0) > 0,
                            "the shown tab has a row with its name, CPU and memory "
                            + "(\(own?.title ?? "no row"), \(own?.cpu ?? -1), \(own?.memory ?? -1); \(monitor.rows.count) rows)")
                self.expect(monitor.rows.contains { $0.kind == .browser && $0.title == "OpenArch" && !$0.canEnd },
                            "OpenArch itself is listed and cannot be ended")
                let frame = frameRow()
                self.expect(frame != nil && frame?.title.contains("example.net") == true
                            && frame?.detail.contains(framed.displayTitle) == true,
                            "a frame from another site has a row that names its tab (\(frame?.title ?? "no row"): \(frame?.detail ?? ""))")
                // Ending the frame's process leaves its tab alone; ending a
                // background tab's puts the tab to sleep.
                let ended = frame.map { monitor.end($0) } ?? false
                let backgroundRow = row(of: background)
                let endedTab = backgroundRow.map { monitor.end($0) } ?? false
                self.eventually({ frameRow() == nil && background.isAsleep }, timeout: 5) { _ in
                    self.expect(ended && frameRow() == nil && framed.pane != nil && !framed.isAsleep,
                                "ending a frame's process takes its row away and keeps the tab")
                    self.expect(endedTab && background.isAsleep && background.pane == nil,
                                "ending a background tab's process puts the tab to sleep (ended \(endedTab), asleep \(background.isAsleep))")
                    window?.close()
                    self.expect(!monitor.isRunning && monitor.rows.isEmpty, "closing the window stops measuring")
                    self.browser.close(framed)
                    self.browser.close(background)
                    done()
                }
            }
        }
    }

    /// One row per process from made-up tasks: names, owners and order.
    private func taskRowsTest() {
        let first = Item(kind: .tab, title: "Nachrichten", url: "https://news.example/")
        let second = Item(kind: .tab, title: "Laden", url: "https://shop.example/")
        typealias Info = TaskMonitor.TaskInfo
        let tasks = [
            Info(id: 1, kind: .browser, title: "Browser", pid: 10, cpu: 3, memory: 400 << 20, canEnd: false),
            Info(id: 2, kind: .GPU, title: "GPU Process", pid: 11, cpu: 5, memory: 300 << 20),
            Info(id: 20, kind: .page, title: "Tab: News", pid: 20, cpu: 12, memory: 200 << 20, network: 2048),
            Info(id: 21, kind: .worker, title: "Service Worker: https://news.example/sw.js", pid: 20, cpu: 12, memory: 200 << 20),
            Info(id: 30, kind: .page, title: "Tab: Shop", pid: 30, cpu: 1, memory: 150 << 20),
            Info(id: 40, root: 20, kind: .page, title: "Subframe: https://ads.example/", pid: 40, cpu: 96, memory: 500 << 20, network: 1024),
            Info(id: 41, root: 30, kind: .page, title: "Subframe: https://ads.example/", pid: 40, cpu: 96, memory: 500 << 20, network: 1024),
            Info(id: 50, kind: .extension, title: "Extension: Blocker", pid: 50),
            Info(id: 60, kind: .page, title: "Tab: Starting", pid: 0),
            Info(id: 61, kind: .page, title: "Tab: Starting too", pid: 0),
        ]
        let rows = TaskMonitor.rows(from: tasks, tabs: [20: first, 30: second]) { $0 === first ? "Arbeit" : nil }
        expect(rows.count == 8, "tasks of one process share a row, tasks without a process have their own (\(rows.count) rows)")
        let tab = rows.first { $0.id == 20 }
        expect(tab?.title == "Nachrichten" && tab?.item === first && tab?.tabs.count == 1
               && tab?.detail == "Arbeit · Service Worker: https://news.example/sw.js" && tab?.network == 2048,
               "a tab's row has OpenArch's name for it, its space and what else runs in its process (\(tab?.detail ?? ""))")
        let frame = rows.first { $0.id == 40 }
        expect(frame?.isFrame == true && frame?.title == "Subframe: https://ads.example/" && frame?.item === first
               && frame?.tabs.isEmpty == true && frame?.detail == L("in %@", [first, second].map { L("„%@“", $0.displayTitle) }.joined(separator: ", "))
               && frame?.network == 2048,
               "a frame's row names the tabs it is in and goes to the first (\(frame?.detail ?? ""))")
        let own = rows.first { $0.kind == .browser }
        expect(own?.title == "OpenArch" && own?.canEnd == false && rows.first { $0.id == 50 }?.cpu == nil,
               "OpenArch's own row cannot be ended; a process not measured yet has no numbers")
        let byCPU = TaskMonitor.sorted(rows, by: .cpu, reversed: false)
        let byName = TaskMonitor.sorted(rows, by: .name, reversed: false)
        expect(byCPU.first?.id == 40 && byCPU.dropFirst().first?.id == 20 && byName.first?.title == "Extension: Blocker"
               && TaskMonitor.sorted(rows, by: .memory, reversed: true).last?.id == 40,
               "rows sort by CPU, heaviest first, by name and by memory")
        expect(TaskFormat.memory(200 << 20).contains("200") && TaskFormat.cpu(12.34).contains("12")
               && TaskFormat.rate(2048).contains("2"), "CPU, memory and network read as numbers with units")
    }
}
