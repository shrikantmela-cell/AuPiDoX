import CoreSearch
import DesignSystem
import SwiftUI

struct NewVaultNoteSheet: View {
    @Binding var title: String
    @Binding var bodyText: String
    let onSeal: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextEditor(text: $bodyText)
                    .frame(minHeight: 160)
            }
            .navigationTitle("New Vault Note")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Seal", action: onSeal).bold()
                }
            }
        }
    }
}

struct UnlockedVaultListView: View {
    let results: [VaultSearchHit]
    let onDelete: (IndexSet) -> Void

    var body: some View {
        if results.isEmpty {
            ContentUnavailableView(
                "Vault Empty",
                systemImage: "lock.doc",
                description: Text("Tap + to store an AES-256-GCM encrypted note.")
            )
        } else {
            List {
                ForEach(results) { hit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.title.isEmpty ? "Untitled Secret" : hit.title).font(.headline)
                        Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .onDelete(perform: onDelete)
            }
        }
    }
}
