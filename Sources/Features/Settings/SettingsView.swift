import CoreMonetization
import CoreSecurity
import CoreStorage
import DesignSystem
import SwiftUI

public struct SettingsView: View {
    private let storeManager: StoreKitManager
    private let sessionManager: VaultSessionManager?
    private let backupService: BackupExportService?

    @State private var selectedAutoLock: AutoLockInterval = .oneMinute
    @State private var byokConsentGranted = false
    @State private var exportPassword = ""
    @State private var statusMessage = ""
    @State private var isPro = false

    private let privacyURL = URL(
        string: "https://github.com/shrikantmela-cell/AuPiDoX/blob/main/AppStoreSubmission/PRIVACY_POLICY.md"
    )
    private let termsURL = URL(
        string: "https://github.com/shrikantmela-cell/AuPiDoX/blob/main/README.md"
    )

    public init(
        storeManager: StoreKitManager,
        sessionManager: VaultSessionManager? = nil,
        backupService: BackupExportService? = nil
    ) {
        self.storeManager = storeManager
        self.sessionManager = sessionManager
        self.backupService = backupService
    }

    public var body: some View {
        Form {
            brandHeaderSection
            trustCharterSection
            securitySection
            aiPrivacySection
            exportSection
            proSection
        }
        .navigationTitle("Settings")
        .task {
            isPro = await storeManager.currentEntitlement.isPro
            if let sessionManager {
                selectedAutoLock = sessionManager.currentAutoLockInterval
            }
        }
    }

    private var brandHeaderSection: some View {
        Section {
            HStack(spacing: 14) {
                Image("AuPiDoXLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("AuPiDoX").font(.headline).foregroundStyle(MiTheme.royalNavy)
                    Text("Infinite Wisdom, Sealed in Gold").font(.caption).foregroundStyle(MiTheme.brandGold)
                    if isPro {
                        Text("Pro Supporter Active").font(.caption2.bold()).foregroundStyle(.green)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var trustCharterSection: some View {
        Section("Trust Charter") {
            Text("Zero ads. Zero tracking. Zero mandatory accounts. Notes, Vault, search, and exports stay free.")
                .font(.footnote)
        }
    }

    private var securitySection: some View {
        Section("Vault Security") {
            Picker("AutoLock Timer", selection: $selectedAutoLock) {
                Text("Immediate").tag(AutoLockInterval.immediate)
                Text("30 Seconds").tag(AutoLockInterval.thirtySeconds)
                Text("1 Minute").tag(AutoLockInterval.oneMinute)
                Text("5 Minutes").tag(AutoLockInterval.fiveMinutes)
            }
            .onChange(of: selectedAutoLock) {
                sessionManager?.setAutoLockInterval(selectedAutoLock)
            }
            .accessibilityLabel("Vault AutoLock Interval")

            Text("Clipboard copies from Secret Vault automatically clear after 30 seconds.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Configure an optional Duress Decoy PIN when setting up or updating Secret Vault.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var aiPrivacySection: some View {
        Section("On-Device AI & BYOK Privacy") {
            Toggle("Allow Explicit BYOK Cloud Consent (Unlocked Notes Only)", isOn: $byokConsentGranted)
                .accessibilityLabel("BYOK Cloud Consent Toggle")
            Text("Secret Vault notes are blocked at the type level from leaving the device.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var exportSection: some View {
        Section("Encrypted Backup & Open Export") {
            SecureField("Backup Passphrase", text: $exportPassword)
                .accessibilityLabel("Vault Backup Passphrase")
            Button("Export Encrypted .vaultbackup") {
                Task { await runEncryptedExport() }
            }
            .accessibilityLabel("Export Encrypted Vault Backup")
            Button("Export Markdown + JSON (.zip)") {
                Task { await runMarkdownZipExport() }
            }
            .accessibilityLabel("Export Markdown Zip")
            if !statusMessage.isEmpty {
                Text(statusMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var proSection: some View {
        Section("AuPiDoX Pro") {
            NavigationLink("Manage AuPiDoX Pro") {
                PaywallView(storeManager: storeManager)
            }
            .accessibilityLabel("Open AuPiDoX Pro Paywall")
            if let privacyURL {
                Link("Privacy Policy", destination: privacyURL)
            }
            if let termsURL {
                Link("Terms of Use", destination: termsURL)
            }
        }
    }

    private func runEncryptedExport() async {
        guard let backupService, !exportPassword.isEmpty else {
            statusMessage = "Enter a passphrase before exporting."
            return
        }
        do {
            let grant = sessionManager?.activeGrant
            let data = try await backupService.exportVaultBackup(passphrase: exportPassword, grant: grant)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("AuPiDoX.vaultbackup")
            try data.write(to: url, options: [.atomic])
            statusMessage = "Saved encrypted backup (\(data.count) bytes)."
        } catch {
            statusMessage = "Backup export failed."
        }
    }

    private func runMarkdownZipExport() async {
        guard let backupService else { return }
        do {
            let data = try await backupService.exportMarkdownZip(includeVaultNotes: false, grant: nil)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("AuPiDoX_Markdown.zip")
            try data.write(to: url, options: [.atomic])
            statusMessage = "Exported Markdown ZIP (\(data.count) bytes, Vault excluded)."
        } catch {
            statusMessage = "Markdown export failed."
        }
    }
}
