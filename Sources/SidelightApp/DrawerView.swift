import SidelightCore
import SwiftUI

/// The queue, the notes, and the record of what was sent and done.
struct DrawerView: View {
    let model: AppModel
    @Binding var drawer: PanelView.Drawer
    @State private var newTask = ""
    @State private var newNote = ""
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            tabs
            if let problem = model.store.problem { Text(problem).font(Theme.font(13)).foregroundStyle(Theme.quiet) }
            switch drawer {
            case .queue: queue
            case .notes: notes
            case .record: record
            }
        }
        .font(Theme.font(13))
        .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 14)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(PanelView.Drawer.allCases) { tab in
                Button { withAnimation(reduceMotion ? nil : Theme.spring) { drawer = tab } } label: {
                    Text(tab.rawValue).font(Theme.font(13, .semibold)).foregroundStyle(Theme.foam.opacity(drawer == tab ? 1 : 0.6))
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background { if drawer == tab { Capsule().fill(.white.opacity(0.16)).matchedGeometryEffect(id: "tab", in: selection) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(drawer == tab ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.06), in: Capsule())
    }

    private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        ScrollView { VStack(alignment: .leading, spacing: 8, content: rows).padding(.horizontal, 8).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 150)
    }

    private func empty(_ text: String) -> some View { Text(text).font(Theme.font(13)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true) }

    // MARK: Queue

    @ViewBuilder private var queue: some View {
        list {
            if model.store.tasks.isEmpty { empty("Tasks you add here wait until you run them.") }
            ForEach(model.store.tasks) { task in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: symbol(task.status)).foregroundStyle(tint(task.status)).frame(width: 16).accessibilityLabel(status(task.status))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                        if !task.result.isEmpty { Text(task.result).font(Theme.font(13)).foregroundStyle(Theme.quiet) }
                    }
                    Spacer(minLength: 4)
                    if task.status == .waiting {
                        IconButton("Move up", "arrow.up") { model.store.moveTask(task.id, by: -1) }
                    } else if task.status == .needsAttention {
                        IconButton("Put back in the queue", "arrow.counterclockwise") { model.store.setStatus(task.id, .waiting) }
                    }
                    if task.status != .running { IconButton("Remove task", "xmark") { model.store.removeTask(task.id) } }
                }
            }
        }
        HStack {
            TextField("Add a task", text: $newTask).glassField().onSubmit { model.store.addTask(newTask); newTask = "" }
            Button("Run next") { model.runNextTask() }.buttonStyle(PillButton())
                .disabled(model.store.next == nil || model.engine.phase.isTaskActive || isDemoOnly)
                .help(isDemoOnly ? "Connect a model in Settings to run tasks" : "Start the next waiting task")
        }
        if model.store.tasks.contains(where: { $0.status == .done }) { Button("Clear finished") { model.store.clearFinished() }.buttonStyle(.link) }
    }

    private var isDemoOnly: Bool { model.preferences.provider == .demo && model.afterDemo == nil }

    private func symbol(_ s: QueuedTask.Status) -> String {
        switch s { case .waiting: "circle"; case .running: "circle.dotted"; case .done: "checkmark.circle.fill"; case .needsAttention: "exclamationmark.circle" }
    }
    private func tint(_ s: QueuedTask.Status) -> Color {
        switch s { case .waiting: .secondary; case .running: Lamp.amber; case .done: Lamp.green; case .needsAttention: Lamp.amber }
    }
    private func status(_ s: QueuedTask.Status) -> String {
        switch s { case .waiting: "Waiting"; case .running: "Running"; case .done: "Done"; case .needsAttention: "Needs attention" }
    }

    // MARK: Notes

    @ViewBuilder private var notes: some View {
        list {
            if model.store.notes.isEmpty { empty("Notes are kept between sessions and shared with the model at the start of each conversation.") }
            ForEach(model.store.notes) { note in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text).textSelection(.enabled)
                        if note.byAssistant { Text("Saved by Sidelight").font(.caption).foregroundStyle(Theme.quiet) }
                    }
                    Spacer(minLength: 4)
                    IconButton("Remove note", "xmark") { model.store.removeNote(note.id) }
                }
            }
        }
        TextField("Add a note", text: $newNote).glassField().onSubmit { model.store.addNote(newNote, byAssistant: false); newNote = "" }
    }

    // MARK: Record

    @ViewBuilder private var record: some View {
        list {
            if model.engine.activity.isEmpty { empty("Every picture sent and every action taken is listed here. The record is kept in memory until you quit.") }
            ForEach(model.engine.activity.reversed()) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.date, format: .dateTime.hour().minute().second()).font(.caption.monospacedDigit()).foregroundStyle(Theme.quiet)
                    Image(systemName: symbol(item.kind)).frame(width: 14).foregroundStyle(Theme.quiet).accessibilityHidden(true)
                    Text(item.text).font(Theme.font(13)).textSelection(.enabled)
                }
            }
        }
        if !model.engine.activity.isEmpty { Button("Clear record") { model.engine.clearActivity() }.buttonStyle(.link) }
    }

    private func symbol(_ kind: ActivityItem.Kind) -> String {
        switch kind { case .transmitted: "arrow.up.right"; case .controlled: "cursorarrow"; case .decision: "hand.raised"; case .info: "info.circle" }
    }
}
