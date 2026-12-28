import CoreAI
import CoreMonetization
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct HomeView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool
    @State var searchText = ""
    @State var isTasksSelected = false
    @State var isGridLayout = true
    @State var selectedFolder = "All"
    @State var notes: [Note] = []
    @State var trashedNotes: [Note] = []
    @State var customFolders: [NoteFolder] = []
    @State var tasks: [QuickTask] = []
    @State var newTaskTitle = ""
    @State var searchHits: [MainSearchHit] = []
    @State var errorMessage: String?
    @State var showNewFolderSheet = false
    @State var showTrashSheet = false
    @State var showPermissionAlert = false

    let builtInFolders = ["All", "Pinned", "Personal", "Work", "Archive"]
    let mainDB: MainDatabase
    let searchService: MainSearchService
    let onOpenVault: () -> Void
    let onOpenSettings: () -> Void
    let onCreateNote: () -> Void
    let onVoiceCapture: () -> Void
    let onScanDocument: () -> Void
    let onSelectNote: (Note) -> Void
    let onMoveToVault: (Note) -> Void
    let onDataChanged: () -> Void

    public init(
        mainDB: MainDatabase,
        searchService: MainSearchService,
        onOpenVault: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onCreateNote: @escaping () -> Void,
        onVoiceCapture: @escaping () -> Void = {},
        onScanDocument: @escaping () -> Void = {},
        onSelectNote: @escaping (Note) -> Void,
        onMoveToVault: @escaping (Note) -> Void = { _ in },
        onDataChanged: @escaping () -> Void
    ) {
        self.mainDB = mainDB
        self.searchService = searchService
        self.onOpenVault = onOpenVault
        self.onOpenSettings = onOpenSettings
        self.onCreateNote = onCreateNote
        self.onVoiceCapture = onVoiceCapture
        self.onScanDocument = onScanDocument
        self.onSelectNote = onSelectNote
        self.onMoveToVault = onMoveToVault
        self.onDataChanged = onDataChanged
    }

    private var gridColumns: [GridItem] {
        let count = horizontalSizeClass == .regular ? 3 : 2
        return Array(repeating: GridItem(.flexible()), count: count)
    }

    private var folderNames: [String] {
        builtInFolders + customFolders.map(\.name)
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
            return base.filter { $0.isPinned && !$0.isArchived }
        case "Personal":
            return base.filter { $0.tags.contains("personal") && !$0.isArchived }
        case "Work":
            return base.filter { $0.tags.contains("work") && !$0.isArchived }
        case "Archive":
            return base.filter(\.isArchived)
        case "All":
            return base.filter { !$0.isArchived }
        default:
            let matchFolder = customFolders.first { $0.name == selectedFolder }
            return base.filter { $0.folderID == matchFolder?.id && !$0.isArchived }
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                if let errorMessage {
                    errorBanner(errorMessage)
                }

                let digest = DailyDigestBuilder().buildDigest(unlockedTasks: tasks)
                if digest.pendingCount > 0 && !isTasksSelected {
                    HomeDigestBannerView(digest: digest)
                }

                Picker("View", selection: $isTasksSelected) {
                    Text("Notes").tag(false)
                    Text("Tasks").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .accessibilityIdentifier("homeSegmentPicker")

                if isTasksSelected {
                    HomeTasksSectionView(
                        newTaskTitle: $newTaskTitle,
                        tasks: tasks,
                        onAdd: addTask,
                        onToggle: toggleTask,
                        onDelete: deleteTasks
                    )
                } else {
                    notesSection
                }
            }
            .background(colorScheme == .dark ? MiTheme.oledBlack : Color(.systemGroupedBackground))
            .searchable(text: $searchText, prompt: "Search unlocked notes...")
            .focused($searchFocused)
            .onChange(of: searchText) { Task { await runSearch() } }
            .task { await reloadData() }
            .toolbar { homeToolbar }
            .overlay(alignment: .bottomTrailing) { floatingActionControls }
            .sheet(isPresented: $showNewFolderSheet) {
                HomeFolderCreationSheet { name in
                    Task {
                        _ = try? await mainDB.createFolder(name: name)
                        await reloadData()
                    }
                }
            }
            .sheet(isPresented: $showTrashSheet) {
                HomeTrashSheet(
                    trashedNotes: trashedNotes,
                    onRestore: { id in Task { await restoreTrashed(id) } },
                    onShred: { id in Task { await shredTrashed(id) } }
                )
            }
            .alert("Permission Required", isPresented: $showPermissionAlert) {
                Button("Open Settings") { openAppSettings() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Enable Microphone, Speech, or Camera in iOS Settings to use live capture.")
            }
            .navigationTitle("AuPiDoX")
        }
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.white)
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(Color.red.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal)
    }

    private var floatingActionControls: some View {
        HStack(spacing: 12) {
            if !isTasksSelected {
                Menu {
                    Button { onCreateNote() } label: { Label("New Note", systemImage: "square.and.pencil") }
                    Button { onVoiceCapture() } label: { Label("Voice Note", systemImage: "mic.fill") }
                    Button { onScanDocument() } label: { Label("Scan Document", systemImage: "camera.viewfinder") }
                } label: {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.callout.bold())
                        .padding(14)
                        .background(MiTheme.royalNavy)
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
                .accessibilityLabel("Voice or Scan Capture")

                Button(action: onCreateNote) {
                    Image(systemName: "plus")
                        .font(.title2.bold())
                        .padding(18)
                        .background(MiTheme.brandGold)
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
                .accessibilityLabel("New Note")
            }
        }
        .padding()
    }

    @ToolbarContentBuilder
    private var homeToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: onOpenVault) { Image(systemName: "lock.shield") }
                .accessibilityLabel("Secret Vault")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showTrashSheet = true } label: { Image(systemName: "trash") }
                .accessibilityLabel("Recently Deleted")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { isGridLayout.toggle() }
            } label: {
                Image(systemName: isGridLayout ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel("Toggle Grid or List")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: onOpenSettings) { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
        }
    }

    private var notesSection: some View {
        VStack(spacing: 10) {
            folderStrip
            if filteredNotes.isEmpty {
                ContentUnavailableView(
                    "No Notes Yet",
                    systemImage: "note.text",
                    description: Text("Tap + to write privately, or pull down to unlock Secret Vault.")
                )
            } else if isGridLayout {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(filteredNotes) { note in
                            Button { onSelectNote(note) } label: { HomeNoteCardView(note: note) }
                                .buttonStyle(.plain)
                                .contextMenu { noteContextActions(for: note) }
                        }
                    }
                    .padding(.horizontal)
                }
                .refreshable { onOpenVault() }
            } else {
                List(filteredNotes) { note in
                    Button { onSelectNote(note) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.title.isEmpty ? "Untitled" : note.title).font(.headline)
                            Text(note.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { Task { await togglePin(note) } } label: {
                            Label(note.isPinned ? "Unpin" : "Pin", systemImage: "pin")
                        }
                        .tint(MiTheme.brandGold)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { Task { await trashNote(note.id) } } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button { Task { await toggleArchive(note) } } label: {
                            Label("Archive", systemImage: "archivebox")
                        }
                        .tint(.indigo)
                        Button { onMoveToVault(note) } label: {
                            Label("Vault", systemImage: "lock.fill")
                        }
                        .tint(MiTheme.royalNavy)
                    }
                }
                .refreshable { onOpenVault() }
            }
        }
    }

    private var folderStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(folderNames, id: \.self) { folder in
                    Button(folder) {
                        withAnimation(.easeInOut(duration: 0.18)) { selectedFolder = folder }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selectedFolder == folder ? MiTheme.royalNavy : .secondary.opacity(0.2))
                    .accessibilityLabel("Folder \(folder)")
                }
                Button { showNewFolderSheet = true } label: {
                    Label("Folder", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("New Folder")
            }
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func noteContextActions(for note: Note) -> some View {
        Button { Task { await togglePin(note) } } label: {
            Label(note.isPinned ? "Unpin" : "Pin", systemImage: "pin")
        }
        Button { Task { await toggleArchive(note) } } label: {
            Label(note.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox")
        }
        Button { onMoveToVault(note) } label: {
            Label("Move to Vault", systemImage: "lock.fill")
        }
        Button(role: .destructive) { Task { await trashNote(note.id) } } label: {
            Label("Move to Trash", systemImage: "trash")
        }
    }
}
