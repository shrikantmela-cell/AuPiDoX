import CoreAI
import CoreMonetization
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct HomeView: View {
    @State private var searchText = ""
    @State private var isTasksSelected = false
    @State private var isGridLayout = true
    @State private var selectedFolder = "All"
    @State private var notes: [Note] = []
    @State private var tasks: [QuickTask] = []
    @State private var newTaskTitle = ""
    @State private var searchHits: [MainSearchHit] = []
    @State private var errorMessage: String?

    private let folders = ["All", "Pinned", "Personal", "Work"]
    private let mainDB: MainDatabase
    private let searchService: MainSearchService
    private let onOpenVault: () -> Void
    private let onOpenSettings: () -> Void
    private let onCreateNote: () -> Void
    private let onSelectNote: (Note) -> Void
    private let onDataChanged: () -> Void

    public init(
        mainDB: MainDatabase,
        searchService: MainSearchService,
        onOpenVault: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onCreateNote: @escaping () -> Void,
        onSelectNote: @escaping (Note) -> Void,
        onDataChanged: @escaping () -> Void
    ) {
        self.mainDB = mainDB
        self.searchService = searchService
        self.onOpenVault = onOpenVault
        self.onOpenSettings = onOpenSettings
        self.onCreateNote = onCreateNote
        self.onSelectNote = onSelectNote
        self.onDataChanged = onDataChanged
    }

    private var filteredNotes: [Note] {
        let base: [Note]
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = notes
        } else {
            let hitIDs = Set(searchHits.map(\.id))
            base = notes.filter { hitIDs.contains($0.id) }
        }
        switch selectedFolder {
        case "Pinned":
            return base.filter(\.isPinned)
        case "Personal":
            return base.filter { $0.tags.contains("personal") }
        case "Work":
            return base.filter { $0.tags.contains("work") }
        default:
            return base
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(Color.red.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal)
                        .accessibilityLabel("Error: \(errorMessage)")
                }

                Picker("View", selection: $isTasksSelected) {
                    Text("Notes").tag(false)
                    Text("Tasks").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .accessibilityIdentifier("homeSegmentPicker")

                if isTasksSelected {
                    tasksSection
                } else {
                    notesSection
                }
            }
            .searchable(text: $searchText, prompt: "Search notes...")
            .onChange(of: searchText) {
                Task { await runSearch() }
            }
            .task {
                await reloadData()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onOpenVault) {
                        Image(systemName: "lock.shield")
                    }
                    .accessibilityLabel("Secret Vault")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            isGridLayout.toggle()
                        }
                    } label: {
                        Image(systemName: isGridLayout ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityLabel("Toggle Grid or List")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isTasksSelected {
                    Button(action: onCreateNote) {
                        Image(systemName: "plus")
                            .font(.title2.bold())
                            .padding(18)
                            .background(MiTheme.brandGold)
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                    .padding()
                    .accessibilityLabel("New Note")
                }
            }
            .navigationTitle("AuPiDoX")
        }
    }

    private var notesSection: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(folders, id: \.self) { folder in
                        Button(folder) {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                selectedFolder = folder
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(selectedFolder == folder ? MiTheme.royalNavy : .secondary.opacity(0.2))
                        .accessibilityLabel("Folder \(folder)")
                    }
                }
                .padding(.horizontal)
            }

            if filteredNotes.isEmpty {
                ContentUnavailableView(
                    "No Notes Yet",
                    systemImage: "note.text",
                    description: Text("Tap + to start writing privately on-device.")
                )
            } else if isGridLayout {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.flexible()), GridItem(.flexible())],
                        spacing: 12
                    ) {
                        ForEach(filteredNotes) { note in
                            Button { onSelectNote(note) } label: {
                                noteCard(note)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
                .refreshable {
                    onOpenVault()
                }
            } else {
                List(filteredNotes) { note in
                    Button { onSelectNote(note) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(note.title.isEmpty ? "Untitled" : note.title)
                                    .font(.headline)
                                if note.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(MiTheme.brandGold)
                                }
                            }
                            Text(note.body)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .refreshable {
                    onOpenVault()
                }
            }
        }
    }

    private func noteCard(_ note: Note) -> some View {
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

    private var tasksSection: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("New quick task...", text: $newTaskTitle)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    newTaskTitle = ""
                    Task {
                        let task = QuickTask(title: trimmed)
                        do {
                            try await mainDB.saveTask(task)
                            await reloadData()
                            onDataChanged()
                        } catch {
                            errorMessage = "Could not save task."
                        }
                    }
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
                            Button {
                                Task {
                                    var updated = task
                                    updated.isCompleted.toggle()
                                    do {
                                        try await mainDB.saveTask(updated)
                                        await reloadData()
                                        onDataChanged()
                                    } catch {
                                        errorMessage = "Could not update task."
                                    }
                                }
                            } label: {
                                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(task.isCompleted ? MiTheme.brandGold : .secondary)
                            }
                            .buttonStyle(.plain)
                            Text(task.title)
                                .strikethrough(task.isCompleted)
                        }
                    }
                    .onDelete { offsets in
                        let toDelete = offsets.map { tasks[$0].id }
                        Task {
                            for id in toDelete {
                                try? await mainDB.deleteTask(id: id)
                            }
                            await reloadData()
                            onDataChanged()
                        }
                    }
                }
            }
        }
    }

    public func reloadData() async {
        do {
            notes = try await mainDB.fetchAllNotes(includeDeleted: false)
            tasks = try await mainDB.fetchTasks()
            await runSearch()
            errorMessage = nil
        } catch {
            errorMessage = "Failed to load stored notes."
        }
    }

    private func runSearch() async {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            return
        }
        do {
            searchHits = try await searchService.search(query: trimmed)
            errorMessage = nil
        } catch {
            searchHits = []
            errorMessage = "Search failed. Please try again."
        }
    }
}
