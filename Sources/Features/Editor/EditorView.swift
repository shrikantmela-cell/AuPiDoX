import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct EditorView: View {
    @Binding public var title: String
    @Binding public var bodyText: String
    @State private var findQuery = ""
    @State private var showFindBar = false
    @State private var matchIndex = 0
    private let finder = InNoteFinder()
    private let assistant = LocalAIAssistant()

    public init(title: Binding<String>, bodyText: Binding<String>) {
        self._title = title
        self._bodyText = bodyText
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
                    Button("↑") { matchIndex = finder.stepPrevious(currentIndex: matchIndex, totalMatches: matches.count) }
                    Button("↓") { matchIndex = finder.stepNext(currentIndex: matchIndex, totalMatches: matches.count) }
                }
                .padding(.horizontal)
            }
            TextField("Title", text: $title)
                .font(.title2.bold())
                .padding(.horizontal)
            TextEditor(text: $bodyText)
                .padding(.horizontal)
        }
        .toolbar {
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
