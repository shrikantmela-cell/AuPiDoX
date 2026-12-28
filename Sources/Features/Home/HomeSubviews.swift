import CoreAI
import CoreStorage
import DesignSystem
import SwiftUI

struct HomeNoteCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(note.title.isEmpty ? "Untitled" : note.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if note.expiresAt != nil {
                    Image(systemName: "flame.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Self-destruct timer active")
                }
                if note.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(MiTheme.brandGold)
                        .accessibilityLabel("Pinned")
                }
            }
            Text(note.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(4)
            Spacer(minLength: 0)
            if !note.tags.isEmpty {
                Text(note.tags.joined(separator: " • "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(MiTheme.paperColor(rawValue: note.paperTint.rawValue, colorScheme: colorScheme))
        .overlay(
            RoundedRectangle(cornerRadius: MiTheme.cardCornerRadius)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: MiTheme.cardCornerRadius))
    }
}

struct HomeDigestBannerView: View {
    let digest: DailyDigest

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.max.fill")
                .foregroundStyle(MiTheme.brandGold)
            VStack(alignment: .leading, spacing: 2) {
                Text("Daily Digest")
                    .font(.caption.bold())
                    .foregroundStyle(MiTheme.royalNavy)
                Text("\(digest.pendingCount) pending tasks (\(digest.overdueCount) due)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(10)
        .background(MiTheme.sky.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .accessibilityLabel("Daily Digest: \(digest.pendingCount) pending tasks")
    }
}

struct HomeFolderCreationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var folderName = ""
    let onCreate: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Folder Name", text: $folderName)
                    .accessibilityLabel("New Folder Name")
            }
            .navigationTitle("New Folder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onCreate(trimmed)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct HomeTrashSheet: View {
    @Environment(\.dismiss) private var dismiss
    let trashedNotes: [Note]
    let onRestore: (UUID) -> Void
    let onShred: (UUID) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if trashedNotes.isEmpty {
                    ContentUnavailableView(
                        "Trash Empty",
                        systemImage: "trash",
                        description: Text("Deleted notes stay recoverable here for 30 days.")
                    )
                } else {
                    List(trashedNotes) { note in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(note.title.isEmpty ? "Untitled" : note.title)
                                    .font(.headline)
                                Text(note.body)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Restore") { onRestore(note.id) }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Restore \(note.title)")
                            Button(role: .destructive) { onShred(note.id) } label: {
                                Image(systemName: "flame")
                            }
                            .accessibilityLabel("Permanently Delete \(note.title)")
                        }
                    }
                }
            }
            .navigationTitle("Recently Deleted")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct HomeTasksSectionView: View {
    @Binding var newTaskTitle: String
    let tasks: [QuickTask]
    let onAdd: (String, TaskRecurrence) -> Void
    let onToggle: (QuickTask) -> Void
    let onDelete: (IndexSet) -> Void
    @State private var selectedRecurrence: TaskRecurrence = .none

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("New quick task...", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New quick task")
                Picker("Repeat", selection: $selectedRecurrence) {
                    ForEach(TaskRecurrence.allCases, id: \.self) { cadence in
                        Text(cadence.displayLabel).tag(cadence)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Task Recurrence")
                Button("Add") {
                    let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    newTaskTitle = ""
                    onAdd(trimmed, selectedRecurrence)
                }
                .buttonStyle(.borderedProminent)
                .tint(MiTheme.royalNavy)
                .accessibilityLabel("Add Task")
            }
            .padding(.horizontal)

            if tasks.isEmpty {
                ContentUnavailableView(
                    "No Tasks Yet",
                    systemImage: "checklist",
                    description: Text("Add quick reminders above.")
                )
            } else {
                List {
                    ForEach(tasks) { task in
                        HStack {
                            Button { onToggle(task) } label: {
                                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(task.isCompleted ? MiTheme.brandGold : .secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(task.isCompleted ? "Mark Incomplete" : "Mark Complete")
                            VStack(alignment: .leading) {
                                Text(task.title)
                                    .strikethrough(task.isCompleted)
                                if task.recurrence != .none {
                                    Text(task.recurrence.displayLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete(perform: onDelete)
                }
            }
        }
    }
}
