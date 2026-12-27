import CoreSearch
import DesignSystem
import SwiftUI

struct UnlockedVaultListView: View {
    let results: [VaultSearchHit]
    let onCopySnippet: (String) -> Void
    let onDelete: (IndexSet) -> Void

    var body: some View {
        if results.isEmpty {
            ContentUnavailableView(
                "Vault Empty",
                systemImage: "lock.doc",
                description: Text("Tap + to add an AES-256-GCM encrypted note.")
            )
        } else {
            List {
                ForEach(results) { hit in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.title.isEmpty ? "Secret Note" : hit.title)
                                .font(.headline)
                            Text(hit.snippet)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button {
                            onCopySnippet(hit.snippet)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy Vault Note Securely")
                    }
                }
                .onDelete(perform: onDelete)
            }
        }
    }
}

struct NewVaultNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var title: String
    @Binding var bodyText: String
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                    .accessibilityLabel("Secret Note Title")
                TextEditor(text: $bodyText)
                    .frame(minHeight: 180)
                    .accessibilityLabel("Secret Note Body")
            }
            .navigationTitle("New Secret Note")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityLabel("Cancel Vault Note")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Seal") { onSave() }
                        .accessibilityLabel("Seal Vault Note")
                }
            }
        }
    }
}
