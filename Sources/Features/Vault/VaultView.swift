import CoreAI
import CoreSearch
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct VaultView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pinInput = ""
    @State private var confirmPinInput = ""
    @State private var decoyPinInput = ""
    @State private var vaultQuery = ""
    @State private var isSetupRequired = false
    @State private var canUseBiometrics = false
    @State private var activeGrant: VaultAccessGrant?
    @State private var results: [VaultSearchHit] = []
    @State private var statusMessage: String?
    @State private var showNewNoteSheet = false
    @State private var newNoteTitle = ""
    @State private var newNoteBody = ""

    private let sessionManager: VaultSessionManager
    private let vaultDB: VaultDatabase
    private let vaultSearch: EphemeralVaultSearchService
    private let clipboardGuard: ClipboardGuard?

    public init(
        sessionManager: VaultSessionManager,
        vaultDB: VaultDatabase,
        vaultSearch: EphemeralVaultSearchService,
        clipboardGuard: ClipboardGuard? = nil
    ) {
        self.sessionManager = sessionManager
        self.vaultDB = vaultDB
        self.vaultSearch = vaultSearch
        self.clipboardGuard = clipboardGuard
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let grant = activeGrant, grant.isValid {
                    unlockedVaultBody(grant: grant)
                } else if isSetupRequired {
                    setupVaultBody
                } else {
                    lockedVaultBody
                }
            }
            .navigationTitle("Secret Vault")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        lockVault()
                        dismiss()
                    }
                    .accessibilityLabel("Close Secret Vault")
                }
            }
            .onAppear {
                isSetupRequired = !sessionManager.hasConfiguredPIN
                canUseBiometrics = sessionManager.canUseBiometrics
            }
            .onDisappear {
                lockVault()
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
            Text("Set Up Secret Vault").font(.headline)
            Text("Create a PIN to seal private notes with AES-256-GCM and salted PBKDF2-HMAC-SHA256.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            SecureField("New Vault PIN (min 4 digits)", text: $pinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .accessibilityLabel("New Vault PIN")
            SecureField("Confirm Vault PIN", text: $confirmPinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .accessibilityLabel("Confirm Vault PIN")
            SecureField("Optional Decoy PIN", text: $decoyPinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .accessibilityLabel("Optional Decoy PIN")
            if let statusMessage {
                Text(statusMessage).font(.caption).foregroundStyle(.red)
            }
            Button("Create & Unlock Vault") { createVaultPIN() }
                .buttonStyle(.borderedProminent)
                .tint(MiTheme.royalNavy)
                .accessibilityLabel("Create and Unlock Vault")
        }
        .padding()
    }

    private var lockedVaultBody: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.largeTitle)
                .foregroundStyle(MiTheme.royalNavy)
            Text("Secret Vault Locked").font(.headline)
            Text("Pull down past the threshold on Home or enter your PIN to unlock.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityLabel("Pull down threshold or enter PIN to unlock")
            SecureField("Enter Vault PIN", text: $pinInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
                .accessibilityLabel("Enter Vault PIN")
            if let statusMessage {
                Text(statusMessage).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Button("Unlock") {
                let pin = pinInput
                pinInput = ""
                unlockWithPIN(pin)
            }
            .buttonStyle(.borderedProminent)
            .tint(MiTheme.royalNavy)
            .accessibilityLabel("Unlock Secret Vault")

            if canUseBiometrics {
                Button { Task { await unlockWithBiometrics() } } label: {
                    Label("Unlock with Face ID", systemImage: "faceid")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Unlock with Face ID")
            }
        }
        .padding()
    }

    private func unlockedVaultBody(grant: VaultAccessGrant) -> some View {
        UnlockedVaultListView(
            results: results,
            onCopySnippet: { text in
                clipboardGuard?.copySensitive(text, expiresAfter: 30)
                statusMessage = "Copied securely (auto-clears in 30s)."
            },
            onDelete: { offsets in
                let ids = offsets.map { results[$0].id }
                Task {
                    for id in ids { try? await vaultDB.deleteVaultNote(id: id, grant: grant) }
                    await refreshVault(grant: grant)
                }
            }
        )
        .searchable(text: $vaultQuery, prompt: "VaultSearch Secret Vault...")
        .onChange(of: vaultQuery) { runVaultSearch(grant: grant) }
        .toolbar { unlockedToolbar }
        .sheet(isPresented: $showNewNoteSheet) {
            NewVaultNoteSheet(title: $newNoteTitle, bodyText: $newNoteBody) {
                Task { await sealNewNote(grant: grant) }
            }
        }
        .task { await refreshVault(grant: grant) }
    }

    @ToolbarContentBuilder
    private var unlockedToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Lock") { lockVault() }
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

    private func sealNewNote(grant: VaultAccessGrant) async {
        let note = Note(title: newNoteTitle, body: newNoteBody, boundary: .vault)
        do {
            try await vaultDB.saveVaultNote(note, grant: grant)
            await refreshVault(grant: grant)
            showNewNoteSheet = false
        } catch { statusMessage = "Failed to encrypt note." }
    }

    private func lockVault() {
        vaultSearch.purgeAndZeroize()
        sessionManager.lock()
        activeGrant = nil
        vaultQuery = ""
        results = []
        statusMessage = nil
    }

    private func createVaultPIN() {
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
            try sessionManager.configurePINs(realPIN: real, decoyPIN: decoy)
            isSetupRequired = false
            unlockWithPIN(real)
        } catch { statusMessage = "Unable to configure Vault PIN." }
    }

    private func unlockWithPIN(_ pin: String) {
        let result = sessionManager.unlockWithPINEnforcingBackoff(pin)
        switch result.outcome {
        case .realVault(let grant), .decoyVault(let grant):
            activeGrant = grant
            statusMessage = nil
            Task { await refreshVault(grant: grant) }
        case .denied:
            if result.retryAfter > 0 {
                statusMessage = "Too many attempts. Try again in \(Int(ceil(result.retryAfter)))s."
            } else {
                statusMessage = "Incorrect Vault PIN."
            }
        }
    }

    private func unlockWithBiometrics() async {
        let outcome = await sessionManager.unlockWithBiometrics()
        switch outcome {
        case .realVault(let grant), .decoyVault(let grant):
            activeGrant = grant
            statusMessage = nil
            await refreshVault(grant: grant)
        case .denied:
            statusMessage = "Biometric unlock failed."
        }
    }

    private func refreshVault(grant: VaultAccessGrant) async {
        do {
            let loaded = try await vaultDB.fetchDecryptedNotes(grant: grant)
            vaultSearch.rebuildIndex(from: loaded, grant: grant)
            runVaultSearch(grant: grant)
        } catch { statusMessage = "Unable to decrypt Vault notes." }
    }

    private func runVaultSearch(grant: VaultAccessGrant) {
        guard grant.isValid else {
            results = []
            statusMessage = "Vault search session expired."
            return
        }
        results = vaultSearch.search(query: vaultQuery, grant: grant)
    }
}
