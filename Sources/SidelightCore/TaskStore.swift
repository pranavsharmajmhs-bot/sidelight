import Foundation
import Observation

public struct QueuedTask: Sendable, Equatable, Codable, Identifiable {
    public enum Status: String, Sendable, Codable { case waiting, running, done, needsAttention }
    public let id: UUID
    public var title: String
    public var status: Status
    public var result: String
    public let created: Date
}

public struct Note: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public var text: String
    public var byAssistant: Bool
    public let created: Date
}

/// The queue and the notes, kept in one readable JSON file on this Mac.
@MainActor @Observable public final class TaskStore {
    struct Contents: Codable { var tasks: [QueuedTask] = []; var notes: [Note] = [] }

    public private(set) var tasks: [QueuedTask] = []
    public private(set) var notes: [Note] = []
    /// Set when the file could not be read or written, for display to the user.
    public private(set) var problem: String?
    @ObservationIgnored private let file: URL?

    /// Pass nil to keep everything in memory.
    public init(file: URL?) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let contents = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            notes = contents.notes
            // A task that was running when the app quit is never restarted on its own.
            tasks = contents.tasks.map {
                var task = $0
                if task.status == .running { task.status = .needsAttention; task.result = "Sidelight quit while this was running." }
                return task
            }
        } catch {
            // Keep the unreadable file instead of overwriting it.
            let backup = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: backup)
            problem = "The saved queue and notes could not be read. The old file was kept as \(backup.lastPathComponent)."
        }
    }

    public var next: QueuedTask? { tasks.first { $0.status == .waiting } }

    @discardableResult public func addTask(_ title: String) -> QueuedTask? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let task = QueuedTask(id: UUID(), title: title, status: .waiting, result: "", created: Date())
        tasks.append(task)
        save()
        return task
    }

    public func setStatus(_ id: UUID, _ status: QueuedTask.Status, result: String = "") {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].status = status
        tasks[i].result = result
        save()
    }

    public func moveTask(_ id: UUID, by offset: Int) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        let j = min(max(i + offset, 0), tasks.count - 1)
        tasks.insert(tasks.remove(at: i), at: j)
        save()
    }

    public func removeTask(_ id: UUID) { tasks.removeAll { $0.id == id }; save() }
    public func clearFinished() { tasks.removeAll { $0.status == .done }; save() }

    public func addNote(_ text: String, byAssistant: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        notes.append(Note(id: UUID(), text: text, byAssistant: byAssistant, created: Date()))
        save()
    }

    public func removeNote(_ id: UUID) { notes.removeAll { $0.id == id }; save() }

    private func save() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Contents(tasks: tasks, notes: notes)).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            problem = nil
        } catch {
            problem = "The queue and notes could not be saved. \(error.localizedDescription)"
        }
    }
}
