import CoreMonetization
import CoreStorage
import DesignSystem
import SwiftUI

public struct TasksView: View {
    @State private var tasks: [QuickTask] = []
    @State private var newTaskTitle = ""

    public init() {}

    public var body: some View {
        VStack {
            HStack {
                TextField("New quick task...", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    guard !newTaskTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    tasks.insert(QuickTask(title: newTaskTitle), at: 0)
                    newTaskTitle = ""
                }
            }
            .padding()
            List($tasks) { $task in
                Toggle(isOn: $task.isCompleted) {
                    Text(task.title)
                        .strikethrough(task.isCompleted)
                }
            }
        }
    }
}
