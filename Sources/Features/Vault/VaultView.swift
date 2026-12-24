import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct VaultView: View {
    @State private var pinInput = ""
    @State private var confirmPinInput = ""
    @State private var decoyPinInput = ""
    @State private var vaultQuery = ""
    @State private var isSetupRequired = false
    @State private var canUseBiometrics = false
    @State private var activeGrant: VaultAccessGrant?
    @State private var decryptedNotes: [Note] = []
    @State private var results: [VaultSearchHit] = []
    @State private var statusMessage: String?
    @State private var showNewNoteSheet = false
    @State private var newNoteTitle = ""
    @State private var newNoteBody = ""

    private let sessionManager: VaultSessionManager
    private let vaultDB: VaultDatabase
    private let vaultSearch: EphemeralVaultSearchService

    public init(
        sessionManager: VaultSessionManager,
        vaultDB: VaultDatabase,
        vaultSearch: EphemeralVaultSearchService
    ) {
        self.sessionManager = sessionManager
        self.vaultDB = vaultDB
        self.vaultSearch = vaultSearch
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let grant = activeGrant {
                    unlockedVaultBody(grant: grant)
                } else if isSetupRequired {
                    setupVaultBody
                } else {
                    lockedVaultBody
                }
            }
            .navigationTitle("Secret Vault")
            .task {
                isSetupRequired = !(await sessionManager.hasConfiguredPINs)
                canUseBiometrics = await sessionManager.canUseBiometrics
            }
        }
    }

    private var setupVaultBody: some View {
        VStack(spacing: 14) {
            Image("AuPiDoXLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            Text("Set Up Secret Vault")
                .font(.headline)
            Text("Create a PIN to seal private notes with AES-256-GCM and salted PBKDF2-HMAC-SHA256.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            SecureField("New Vault PIN (min 4 digits)", text: $pinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            SecureField("Confirm Vault PIN", text: $confirmPinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            SecureField("Optional Decoy PIN", text: $decoyPinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button("Create & Unlock Vault") {
                Task { await createVaultPIN() }
            }
            .buttonStyle(.borderedProminent)
            .tint(MiTheme.royalNavy)
        }
        .padding()
    }

    private var lockedVaultBody: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.largeTitle)
                .foregroundStyle(MiTheme.royalNavy)
            Text("Secret Vault Locked")
                .font(.headline)
            SecureField("Enter Vault PIN", text: $pinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button("Unlock") {
                let pin = pinInput
                pinInput = ""
                Task { await unlockWithPIN(pin) }
            }
            .buttonStyle(.borderedProminent)
            .tint(MiTheme.royalNavy)

            if canUseBiometrics {
                Button {
                    Task { await unlockWithBiometrics() }
                } label: {
                    Label("Unlock with Face ID", systemImage: "faceid")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
    }

    private func unlockedVaultBody(grant: VaultAccessGrant) -> some View {
        Group {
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
                            Text(hit.title.isEmpty ? "Untitled Secret" : hit.title)
                                .font(.headline)
                            Text(hit.snippet)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { results[$0].id }
                        Task {
                            for id in ids {
                                try? await vaultDB.deleteEncryptedNote(id: id, grant: grant)
                            }
                            await refreshVault(grant: grant)
                        }
                    }
                }
            }
        }
        .searchable(text: $vaultQuery, prompt: "Search Secret Vault...")
        .onChange(of: vaultQuery) {
            Task { await runVaultSearch(grant: grant) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Lock") {
                    Task {
                        await vaultSearch.purgeAndZeroize()
                        await sessionManager.lock()
                        activeGrant = nil
                        decryptedNotes = []
                        vaultQuery = ""
                        results = []
                        statusMessage = nil
                    }
                }
                .accessibilityLabel("Lock Secret Vault")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newNoteTitle = ""
                    newNoteBody = ""
                    showNewNoteSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Vault Note")
            }
        }
        .sheet(isPresented: $showNewNoteSheet) {
            NavigationStack {
                Form {
                    TextField("Title", text: $newNoteTitle)
                    TextEditor(text: $newNoteBody)
                        .frame(minHeight: 160)
                }
                .navigationTitle("New Vault Note")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Seal") {
                            let note = Note(title: newNoteTitle, body: newNoteBody, boundary: .vault)
                            Task {
                                do {
                                    try await vaultDB.saveEncryptedNote(note, grant: grant)
                                    await refreshVault(grant: grant)
                                    showNewNoteSheet = false
                                } catch {
                                    statusMessage = "Failed to encrypt note."
                                }
                            }
                        }
                        .bold()
                    }
                }
            }
        }
        .task {
            await refreshVault(grant: grant)
        }
    }

    private func createVaultPIN() async {
        guard pinInput.count >= 4 else {
            statusMessage = "PIN must be at least 4 characters."
            return
        }
        guard pinInput == confirmPinInput else {
            statusMessage = "PIN confirmation does not match."
            return
        }
        let real = pinInput
        let decoy = decoyPinInput.isEmpty ? nil : decoyPinInput
        pinInput = ""
        confirmPinInput = ""
        decoyPinInput = ""
        do {
            try await sessionManager.configurePINs(realPIN: real, decoyPIN: decoy)
            isSetupRequired = false
            await unlockWithPIN(real)
        } catch {
            statusMessage = "Unable to configure Vault PIN."
        }
    }

    private func unlockWithPIN(_ pin: String) async {
        do {
            let outcome = try await sessionManager.unlockWithPIN(pin)
            switch outcome {
            case .realVault(let grant), .decoyVault(let grant):
                activeGrant = grant
                statusMessage = nil
                await refreshVault(grant: grant)
            case .rateLimited(let retryAfter):
                statusMessage = "Too many attempts. Try again in \(Int(ceil(retryAfter)))s."
            case .denied:
                statusMessage = "Incorrect Vault PIN."
            }
        } catch {
            statusMessage = "Unable to unlock Vault."
        }
    }

    private func unlockWithBiometrics() async {
        do {
            let grant = try await sessionManager.unlockWithBiometrics()
            activeGrant = grant
            statusMessage = nil
            await refreshVault(grant: grant)
        } catch {
            statusMessage = "Biometric unlock failed."
        }
    }

    private func refreshVault(grant: VaultAccessGrant) async {
        do {
            let loaded = try await vaultDB.fetchDecryptedNotes(grant: grant)
            decryptedNotes = loaded
            await vaultSearch.rebuildIndex(from: loaded, grant: grant)
            await runVaultSearch(grant: grant)
        } catch {
            statusMessage = "Unable to decrypt Vault notes."
        }
    }

    private func runVaultSearch(grant: VaultAccessGrant) async {
        do {
            results = try await vaultSearch.search(query: vaultQuery, grant: grant)
        } catch {
            results = []
            statusMessage = "Vault search session expired."
        }
    }
}
