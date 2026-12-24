import CoreStorage
import DesignSystem
import SwiftUI

struct HomeNoteCardView: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(note.title.isEmpty ? "Untitled" : note.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if note.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(MiTheme.brandGold)
                }
            }
            Text(note.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(4)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(MiTheme.warmCream)
        .clipShape(RoundedRectangle(cornerRadius: MiTheme.cardCornerRadius))
    }
}

struct HomeTasksSectionView: View {
    @Binding var newTaskTitle: String
    let tasks: [QuickTask]
    let onAdd: (String) -> Void
    let onToggle: (QuickTask) -> Void
    let onDelete: (IndexSet) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("New quick task...", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    newTaskTitle = ""
                    onAdd(trimmed)
                }
                .buttonStyle(.borderedProminent)
                .tint(MiTheme.royalNavy)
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
                            Text(task.title)
                                .strikethrough(task.isCompleted)
                        }
                    }
                    .onDelete(perform: onDelete)
                }
            }
        }
    }
}
