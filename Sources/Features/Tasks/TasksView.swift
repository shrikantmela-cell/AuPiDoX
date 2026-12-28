import CoreMonetization
import CoreStorage
import DesignSystem
import SwiftUI
#if canImport(UserNotifications)
import UserNotifications
#endif

public struct TasksView: View {
    @State private var tasks: [QuickTask] = []
    @State private var newTaskTitle = ""
    @State private var selectedRecurrence: TaskRecurrence = .none
    @State private var includeDueDate = false
    @State private var dueDate = Date().addingTimeInterval(3600)

    public init() {}

    public var body: some View {
        VStack(spacing: 10) {
            HStack {
                TextField("New quick task...", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Task Title")
                Button("Add") {
                    let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let task = QuickTask(
                        title: trimmed,
                        dueDate: includeDueDate ? dueDate : nil,
                        recurrence: selectedRecurrence
                    )
                    tasks.insert(task, at: 0)
                    scheduleNotification(for: task)
                    newTaskTitle = ""
                }
                .buttonStyle(.borderedProminent)
                .tint(MiTheme.royalNavy)
                .accessibilityLabel("Add Quick Task")
            }
            .padding(.horizontal)

            HStack {
                Picker("Recurrence", selection: $selectedRecurrence) {
                    ForEach(TaskRecurrence.allCases, id: \.self) { cadence in
                        Text(cadence.displayLabel).tag(cadence)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Task Recurrence")
                Toggle("Due", isOn: $includeDueDate)
                    .labelsHidden()
                    .accessibilityLabel("Enable Due Date")
            }
            .padding(.horizontal)

            if includeDueDate {
                DatePicker("Due Date", selection: $dueDate)
                    .padding(.horizontal)
            }

            List($tasks) { $task in
                Toggle(isOn: $task.isCompleted) {
                    VStack(alignment: .leading) {
                        Text(task.title).strikethrough(task.isCompleted)
                        if task.recurrence != .none {
                            Text(task.recurrence.displayLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityLabel("Toggle \(task.title)")
            }
        }
        .navigationTitle("Tasks")
    }

    private func scheduleNotification(for task: QuickTask) {
        #if canImport(UserNotifications) && os(iOS)
        guard let due = task.dueDate else { return }
        let content = UNMutableNotificationContent()
        content.title = "AuPiDoX Reminder"
        content.body = task.title
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: task.recurrence != .none)
        let req = UNNotificationRequest(identifier: task.id.uuidString, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
        #else
        _ = task
        #endif
    }
}
