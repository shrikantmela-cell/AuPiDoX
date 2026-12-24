import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct EditorView: View {
    @Binding public var title: String
    @Binding public var bodyText: String
    @Binding public var isPinned: Bool
    @Binding public var selectedTag: String
    @State private var findQuery = ""
    @State private var showFindBar = false
    @State private var matchIndex = 0
    private let finder = InNoteFinder()
    private let assistant = LocalAIAssistant()
    private let onSave: () -> Void
    private let onDelete: (() -> Void)?
    private let onMoveToVault: (() -> Void)?

    public init(
        title: Binding<String>,
        bodyText: Binding<String>,
        isPinned: Binding<Bool> = .constant(false),
        selectedTag: Binding<String> = .constant("personal"),
        onSave: @escaping () -> Void = {},
        onDelete: (() -> Void)? = nil,
        onMoveToVault: (() -> Void)? = nil
    ) {
        self._title = title
        self._bodyText = bodyText
        self._isPinned = isPinned
        self._selectedTag = selectedTag
        self.onSave = onSave
        self.onDelete = onDelete
        self.onMoveToVault = onMoveToVault
    }

    public var body: some View {
        let matches = finder.findMatches(query: findQuery, in: bodyText)
        VStack(spacing: 8) {
            if showFindBar {
                HStack {
                    TextField("Find in note...", text: $findQuery)
                        .textFieldStyle(.roundedBorder)
                    Text(matches.isEmpty ? "0 / 0" : "\(matchIndex + 1) / \(matches.count)")
                        .font(.caption.monospacedDigit())
                    Button("↑") {
                        matchIndex = finder.stepPrevious(currentIndex: matchIndex, totalMatches: matches.count)
                    }
                    Button("↓") {
                        matchIndex = finder.stepNext(currentIndex: matchIndex, totalMatches: matches.count)
                    }
                }
                .padding(.horizontal)
            }
            HStack {
                Picker("Folder", selection: $selectedTag) {
                    Text("Personal").tag("personal")
                    Text("Work").tag("work")
                }
                .pickerStyle(.segmented)
                Button {
                    isPinned.toggle()
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(isPinned ? MiTheme.brandGold : .secondary)
                }
                .accessibilityLabel(isPinned ? "Unpin Note" : "Pin Note")
            }
            .padding(.horizontal)

            TextField("Title", text: $title)
                .font(.title2.bold())
                .padding(.horizontal)
            TextEditor(text: $bodyText)
                .padding(.horizontal)
        }
        .navigationTitle("Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if let onMoveToVault {
                        Button(action: onMoveToVault) {
                            Image(systemName: "lock.fill")
                        }
                        .accessibilityLabel("Move to Vault")
                    }
                    if let onDelete {
                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Delete Note")
                    }
                    Button("Save", action: onSave)
                        .bold()
                        .tint(MiTheme.royalNavy)
                        .accessibilityLabel("Save Note")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Button { bodyText.append("\n- [ ] ") } label: { Image(systemName: "checklist") }
                    .accessibilityLabel("Insert Checklist")
                Button { showFindBar.toggle() } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("Find in Note")
                Spacer()
                Button {
                    let bullets = assistant.summarizeThreeBullets(bodyText)
                    if !bullets.isEmpty {
                        bodyText.append("\n\nSummary:\n" + bullets.map { "• \($0)" }.joined(separator: "\n"))
                    }
                } label: {
                    Text("✦ AI")
                }
                .accessibilityLabel("On-Device AI Actions")
            }
        }
    }
}
