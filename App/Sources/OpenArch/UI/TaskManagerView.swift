import AppKit
import OpenArchCore
import OpenArchLocalization
import SwiftUI

/// Fenster › Task-Manager: what every tab, frame, extension and service
/// takes of the processor, the memory and the network, heaviest first, as
/// Arc and Chrome have it. A double click goes to the tab; a process can be
/// ended.
@MainActor
final class TaskManagerWindowController {
    static let shared = TaskManagerWindowController()
    private(set) var window: NSWindow?

    func show(app: AppDelegate) {
        let window = self.window ?? {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = L("Task-Manager")
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 460, height: 260)
            window.contentView = NSHostingView(rootView: TaskManagerView(monitor: .shared))
            window.center()
            window.setFrameAutosaveName("taskManagerWindow")
            // Chrome measures only while the window is open.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                   queue: .main) { _ in
                MainActor.assumeIsolated { TaskMonitor.shared.stop() }
            }
            self.window = window
            return window
        }()
        TaskMonitor.shared.start(app: app)
        if app.selfTest {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

struct TaskManagerView: View {
    let monitor: TaskMonitor
    @State private var selection: Int64?

    static let cpuWidth: CGFloat = 70
    static let memoryWidth: CGFloat = 84
    static let networkWidth: CGFloat = 84

    private var selected: TaskMonitor.Row? {
        monitor.rows.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if monitor.rows.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(monitor.sortedRows) { row in
                            TaskRowView(row: row, isSelected: row.id == selection)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { monitor.show(row) }
                                .simultaneousGesture(TapGesture().onEnded { selection = row.id })
                                .contextMenu {
                                    Button(L("Zum Tab wechseln")) { monitor.show(row) }.disabled(row.item == nil)
                                    Button(L("Prozess beenden")) { end(row) }.disabled(!row.canEnd)
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 260)
    }

    private var header: some View {
        HStack(spacing: 0) {
            columnButton(L("Name"), .name).frame(maxWidth: .infinity, alignment: .leading)
            columnButton(L("CPU"), .cpu).frame(width: Self.cpuWidth, alignment: .trailing)
            columnButton(L("Speicher"), .memory).frame(width: Self.memoryWidth, alignment: .trailing)
            columnButton(L("Netzwerk"), .network).frame(width: Self.networkWidth, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    /// A column's title: a click sorts by it, a second one turns the order.
    private func columnButton(_ title: String, _ column: TaskMonitor.Column) -> some View {
        Button {
            if monitor.sortColumn == column {
                monitor.sortReversed.toggle()
            } else {
                monitor.sortColumn = column
                monitor.sortReversed = false
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if monitor.sortColumn == column {
                    // Names run A to Z, numbers largest first.
                    Image(systemName: (column == .name) != monitor.sortReversed ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(monitor.sortColumn == column ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if monitor.hasMeasured {
                Text(L("Gesamt: %@ CPU · %@", TaskFormat.cpu(monitor.totalCPU), TaskFormat.memory(monitor.totalMemory)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Button(L("Zum Tab wechseln")) {
                if let selected { monitor.show(selected) }
            }
            .disabled(selected?.item == nil)
            Button(L("Prozess beenden")) {
                if let selected { end(selected) }
            }
            .disabled(selected?.canEnd != true)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func end(_ row: TaskMonitor.Row) {
        if monitor.end(row), selection == row.id { selection = nil }
    }
}

private struct TaskRowView: View {
    let row: TaskMonitor.Row
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 0) {
            icon.frame(width: 16, height: 16).padding(.trailing, 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                if !row.detail.isEmpty {
                    Text(row.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(row.detail.isEmpty ? row.title : row.title + "\n" + row.detail)
            Text(row.cpu.map(TaskFormat.cpu) ?? "–")
                .foregroundStyle(cpuStyle)
                .fontWeight((row.cpu ?? 0) >= 50 ? .semibold : .regular)
                .frame(width: TaskManagerView.cpuWidth, alignment: .trailing)
            Text(row.memory.map(TaskFormat.memory) ?? "–")
                .frame(width: TaskManagerView.memoryWidth, alignment: .trailing)
            Text(row.network > 0 ? TaskFormat.rate(row.network) : "–")
                .foregroundStyle(row.network > 0 ? .primary : .tertiary)
                .frame(width: TaskManagerView.networkWidth, alignment: .trailing)
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
    }

    @ViewBuilder private var icon: some View {
        if row.kind == .browser {
            Image(nsImage: NSApp.applicationIconImage).resizable()
        } else if let tab = row.tabs.first,
                  let favicon = tab.favicon ?? FaviconStore.shared.image(forURL: tab.currentURL) {
            Image(nsImage: favicon).resizable().clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: row.symbol).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    /// A process that keeps half a core busy stands out, a whole one more.
    private var cpuStyle: Color {
        switch row.cpu ?? 0 {
        case 100...: .red
        case 50...: .orange
        case 1...: .primary
        default: .secondary
        }
    }
}

/// The numbers as the window shows them.
enum TaskFormat {
    /// Percent of one core, as Activity Monitor counts: "12,3 %".
    static func cpu(_ percent: Double) -> String {
        percent.formatted(.number.precision(.fractionLength(1))) + " %"
    }

    static func memory(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    static func rate(_ bytesPerSecond: Int64) -> String {
        L("%@/s", ByteCountFormatter.string(fromByteCount: bytesPerSecond, countStyle: .binary))
    }
}
