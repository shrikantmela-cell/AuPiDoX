import CoreAI
import CoreStorage
import DesignSystem
import SwiftUI
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Speech)
import Speech
#endif
#if canImport(VisionKit)
import VisionKit
#endif
#if canImport(Vision)
import Vision
#endif

struct EditorAIActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bodyText: String
    let onApply: (TextActionPreview) -> Void
    @State private var selectedKind: TextActionKind = .cleanUp
    @State private var preview: TextActionPreview?
    private let service = OnDeviceTextActionService()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("AI Action", selection: $selectedKind) {
                    ForEach(TextActionKind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedKind) { refreshPreview() }

                ScrollView {
                    Text(preview?.transformedText ?? "")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Spacer()
            }
            .padding()
            .navigationTitle("✦ AI Preview")
            .onAppear { refreshPreview() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if let preview {
                            onApply(preview)
                        }
                        dismiss()
                    }
                    .accessibilityLabel("Apply AI Preview")
                }
            }
        }
    }

    private func refreshPreview() {
        preview = service.preview(action: selectedKind, text: bodyText)
    }
}

struct EditorSnapshotsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let snapshots: [NoteVersionSnapshot]
    let onRestore: (NoteVersionSnapshot) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if snapshots.isEmpty {
                    ContentUnavailableView(
                        "No Snapshots Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Snapshots are saved automatically before edits and AI actions.")
                    )
                } else {
                    List(snapshots) { snap in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(snap.reason).font(.headline)
                                Spacer()
                                Text(snap.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(snap.body).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Button("Restore Snapshot") {
                                onRestore(snap)
                                dismiss()
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Restore Snapshot \(snap.reason)")
                        }
                    }
                }
            }
            .navigationTitle("Version Time-Machine")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

public struct EditorCaptureSheet: View {
    public enum Mode: Int, Identifiable, Sendable {
        case voice = 1
        case scan = 2

        public var id: Int { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    public let mode: Mode
    public let onInsertUnlocked: (String, String) -> Void
    public let onSaveToVault: (String, String) -> Void
    @State private var inputText = ""
    @State private var sensitiveDetected = false
    private let assistant = LocalAIAssistant()

    public init(
        mode: Mode,
        onInsertUnlocked: @escaping (String, String) -> Void,
        onSaveToVault: @escaping (String, String) -> Void
    ) {
        self.mode = mode
        self.onInsertUnlocked = onInsertUnlocked
        self.onSaveToVault = onSaveToVault
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section(mode == .voice ? "Voice Transcript" : "Scanned OCR Text") {
                    TextEditor(text: $inputText)
                        .frame(minHeight: 140)
                        .accessibilityLabel(mode == .voice ? "Microphone Transcript" : "Scan Document OCR")
                        .onChange(of: inputText) {
                            sensitiveDetected = assistant.detectsSensitiveDocument(ocrText: inputText)
                        }
                }
                if sensitiveDetected {
                    Section("Safety Suggestion") {
                        Text("Sensitive document pattern detected. Save directly to Secret Vault?")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Button("Save Directly to Secret Vault") {
                            let structured = assistant.structureTranscript(inputText)
                            onSaveToVault(structured.title, inputText)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(MiTheme.royalNavy)
                    }
                }
                Section("Permissions") {
                    Text("Manage Microphone, Speech Recognition, or Camera access in iOS Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(mode == .voice ? "Voice-to-Note" : "Scan & OCR")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create Note") {
                        let structured = assistant.structureTranscript(inputText)
                        let checklist = structured.checklistItems.map { "- [ ] \($0)" }.joined(separator: "\n")
                        onInsertUnlocked(structured.title, "\(inputText)\n\n\(checklist)")
                        dismiss()
                    }
                }
            }
        }
    }
}
