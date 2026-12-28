import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct EditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var bodyFocused: Bool
    @Binding public var title: String
    @Binding public var bodyText: String
    @Binding public var isPinned: Bool
    @Binding public var selectedTag: String
    @Binding public var paperTint: PaperTint
    @Binding public var selfDestruct: SelfDestructTimer?
    @State private var findQuery = ""
    @State private var showFindBar = false
    @State private var matchIndex = 0
    @State private var showAISheet = false
    @State private var showSnapshotsSheet = false
    @State private var wikiSuggestions: [MainSearchHit] = []
    @State private var backlinks: [MainSearchHit] = []

    private let noteID: UUID?
    private let snapshots: [NoteVersionSnapshot]
    private let searchService: MainSearchService?
    private let finder = InNoteFinder()
    private let onSave: () -> Void
    private let onSnapshotBeforeAI: () -> Void
    private let onRestoreSnapshot: (NoteVersionSnapshot) -> Void
    private let onOpenLinkedNote: (UUID) -> Void
    private let onDelete: (() -> Void)?
    private let onMoveToVault: (() -> Void)?

    public init(
        noteID: UUID? = nil,
        title: Binding<String>,
        bodyText: Binding<String>,
        isPinned: Binding<Bool> = .constant(false),
        selectedTag: Binding<String> = .constant("personal"),
        paperTint: Binding<PaperTint> = .constant(.defaultPaper),
        selfDestruct: Binding<SelfDestructTimer?> = .constant(nil),
        snapshots: [NoteVersionSnapshot] = [],
        searchService: MainSearchService? = nil,
        onSave: @escaping () -> Void = {},
        onSnapshotBeforeAI: @escaping () -> Void = {},
        onRestoreSnapshot: @escaping (NoteVersionSnapshot) -> Void = { _ in },
        onOpenLinkedNote: @escaping (UUID) -> Void = { _ in },
        onDelete: (() -> Void)? = nil,
        onMoveToVault: (() -> Void)? = nil
    ) {
        self.noteID = noteID
        self._title = title
        self._bodyText = bodyText
        self._isPinned = isPinned
        self._selectedTag = selectedTag
        self._paperTint = paperTint
        self._selfDestruct = selfDestruct
        self.snapshots = snapshots
        self.searchService = searchService
        self.onSave = onSave
        self.onSnapshotBeforeAI = onSnapshotBeforeAI
        self.onRestoreSnapshot = onRestoreSnapshot
        self.onOpenLinkedNote = onOpenLinkedNote
        self.onDelete = onDelete
        self.onMoveToVault = onMoveToVault
    }

    public var body: some View {
        let matches = finder.findMatches(query: findQuery, in: bodyText)
        VStack(spacing: 8) {
            if showFindBar {
                inNoteFindBar(matchesCount: matches.count)
            }
            editorHeaderControls
            paperTintBar
            TextField("Title", text: $title)
                .font(.title2.bold())
                .padding(.horizontal)
                .accessibilityLabel("Note Title")
            TextEditor(text: $bodyText)
                .focused($bodyFocused)
                .scrollContentBackground(.hidden)
                .padding(.horizontal)
                .accessibilityLabel("Note Body")
                .onChange(of: bodyText) { Task { await refreshWikiLinks() } }

            if !wikiSuggestions.isEmpty {
                wikiSuggestionBar
            }
            if !backlinks.isEmpty {
                backlinksBar
            }
        }
        .background(MiTheme.paperColor(rawValue: paperTint.rawValue, colorScheme: colorScheme))
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshBacklinks() }
        .sheet(isPresented: $showAISheet) {
            EditorAIActionSheet(bodyText: bodyText) { preview in
                onSnapshotBeforeAI()
                bodyText = preview.transformedText
            }
        }
        .sheet(isPresented: $showSnapshotsSheet) {
            EditorSnapshotsSheet(snapshots: snapshots, onRestore: onRestoreSnapshot)
        }
        .toolbar { editorToolbar }
    }

    private func inNoteFindBar(matchesCount: Int) -> some View {
        HStack {
            TextField("InNoteFind...", text: $findQuery)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("In-Note Find Query")
            Text(matchesCount == 0 ? "0 / 0" : "\(matchIndex + 1) / \(matchesCount)")
                .font(.caption.monospacedDigit())
            Button("↑") {
                matchIndex = finder.stepPrevious(currentIndex: matchIndex, totalMatches: matchesCount)
            }
            .accessibilityLabel("Previous Match")
            Button("↓") {
                matchIndex = finder.stepNext(currentIndex: matchIndex, totalMatches: matchesCount)
            }
            .accessibilityLabel("Next Match")
        }
        .padding(.horizontal)
    }

    private var editorHeaderControls: some View {
        HStack {
            Picker("Folder", selection: $selectedTag) {
                Text("Personal").tag("personal")
                Text("Work").tag("work")
            }
            .pickerStyle(.segmented)
            Menu {
                Button("No Timer") { selfDestruct = nil }
                ForEach(SelfDestructTimer.allCases, id: \.self) { timer in
                    Button("SelfDestruct \(timer.label)") { selfDestruct = timer }
                }
            } label: {
                Image(systemName: selfDestruct == nil ? "flame" : "flame.fill")
                    .foregroundStyle(selfDestruct == nil ? Color.secondary : Color.orange)
            }
            .accessibilityLabel("Self-Destruct expires timer")
            Button { isPinned.toggle() } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(isPinned ? MiTheme.brandGold : Color.secondary)
            }
            .accessibilityLabel(isPinned ? "Unpin Note" : "Pin Note")
        }
        .padding(.horizontal)
    }

    private var paperTintBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tintButton(.defaultPaper, label: "Default")
                tintButton(.warmCream, label: "Cream")
                tintButton(.mint, label: "Mint")
                tintButton(.sky, label: "Sky")
                tintButton(.oledBlack, label: "OLED")
            }
            .padding(.horizontal)
        }
    }

    private func tintButton(_ tint: PaperTint, label: String) -> some View {
        Button(label) { paperTint = tint }
            .font(.caption)
            .buttonStyle(.bordered)
            .tint(paperTint == tint ? MiTheme.brandGold : .secondary)
            .accessibilityLabel("Paper Tint \(label)")
    }

    private var wikiSuggestionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(wikiSuggestions) { hit in
                    Button("WikiLink [[\(hit.title)]]") {
                        if let range = bodyText.range(of: "[[", options: .backwards) {
                            bodyText.replaceSubrange(
                                range.lowerBound..<bodyText.endIndex,
                                with: "[[\(hit.title)]]"
                            )
                        }
                        wikiSuggestions = []
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal)
        }
    }

    private var backlinksBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("Backlinks:")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                ForEach(backlinks) { link in
                    Button(link.title) { onOpenLinkedNote(link.id) }
                        .font(.caption)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal)
        }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 10) {
                Button { showSnapshotsSheet = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("Version Snapshot History")
                Button { showFindBar.toggle() } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("Find in Note")
                if let onMoveToVault {
                    Button(action: onMoveToVault) { Image(systemName: "lock.fill") }
                        .accessibilityLabel("Move to Vault")
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                        .accessibilityLabel("Delete Note")
                }
                Button("Save", action: onSave).bold().tint(MiTheme.royalNavy)
                    .accessibilityLabel("Save Note")
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Button { bodyText.append("\n- [ ] ") } label: { Image(systemName: "checklist") }
                .accessibilityLabel("Insert Checklist")
            Button("**Bold**") { bodyText.append(" **bold** ") }
                .accessibilityLabel("Bold")
            Button("*Italic*") { bodyText.append(" *italic* ") }
                .accessibilityLabel("Italic")
            Button("==Highlight==") { bodyText.append(" ==highlight== ") }
                .accessibilityLabel("Highlight")
            Spacer()
            Button { showAISheet = true } label: { Text("✦ AI") }
                .accessibilityLabel("On-Device AI Actions")
        }
    }

    private func refreshWikiLinks() async {
        guard let searchService, let range = bodyText.range(of: "[[", options: .backwards) else {
            wikiSuggestions = []
            return
        }
        let suffix = String(bodyText[range.upperBound...])
        guard !suffix.contains("]]"), !suffix.contains("\n") else {
            wikiSuggestions = []
            return
        }
        wikiSuggestions = (try? await searchService.wikiLinkSuggestions(prefix: suffix)) ?? []
    }

    private func refreshBacklinks() async {
        guard let searchService, !title.isEmpty else {
            backlinks = []
            return
        }
        let hits = (try? await searchService.search(query: title, limit: 10)) ?? []
        backlinks = hits.filter { $0.id != noteID }
    }
}
