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
    @State private var hits: [MainSearchHit] = []
    private let folders = ["All", "Pinned", "Personal", "Work"]
    private let searchService: MainSearchService
    private let onOpenVault: () -> Void
    private let onOpenSettings: () -> Void
    private let onCreateNote: () -> Void

    public init(
        searchService: MainSearchService,
        onOpenVault: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onCreateNote: @escaping () -> Void
    ) {
        self.searchService = searchService
        self.onOpenVault = onOpenVault
        self.onOpenSettings = onOpenSettings
        self.onCreateNote = onCreateNote
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(folders, id: \.self) { folder in
                            Button(folder) { selectedFolder = folder }
                                .buttonStyle(.borderedProminent)
                                .tint(selectedFolder == folder ? MiTheme.accentAmber : .secondary.opacity(0.2))
                                .accessibilityLabel("Folder \(folder)")
                        }
                    }
                    .padding(.horizontal)
                }

                Picker("View", selection: $isTasksSelected) {
                    Text("Notes").tag(false)
                    Text("Tasks").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if hits.isEmpty {
                    ContentUnavailableView(
                        "No Notes Yet",
                        systemImage: "note.text",
                        description: Text("Tap + to start writing privately on-device.")
                    )
                } else {
                    List(hits) { hit in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.title).font(.headline)
                            Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .refreshable {
                        // Pull-down Secret Vault trigger (Mi Notes gesture).
                        onOpenVault()
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search notes...")
            .onChange(of: searchText) {
                Task { hits = (try? await searchService.search(query: searchText)) ?? [] }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isGridLayout.toggle() } label: {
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
                Button(action: onCreateNote) {
                    Image(systemName: "plus")
                        .font(.title2.bold())
                        .padding(18)
                        .background(MiTheme.accentAmber)
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
                .padding()
                .accessibilityLabel("New Note")
            }
            .navigationTitle("MiVaultNotes")
        }
    }
}
