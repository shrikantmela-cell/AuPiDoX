import DesignSystem
import SwiftUI

public struct OnboardingView: View {
    public let onFinish: () -> Void

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    public var body: some View {
        TabView {
            VStack(spacing: 16) {
                Image("AuPiDoXCompleteIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                Text("Zero-Clutter Notes")
                    .font(.title2.bold())
                Text("Launch straight into writing with instant search and checklists.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            onboardingPage(
                icon: "lock.shield",
                title: "Fortress Secret Vault",
                subtitle: "AES-256-GCM encryption, PBKDF2-HMAC-SHA256 PIN hardening, and RAM-only Vault Search."
            )
            VStack(spacing: 16) {
                Image("AuPiDoXLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                Text("AuPiDoX")
                    .font(.title.bold())
                    .foregroundStyle(MiTheme.royalNavy)
                Text("Infinite Wisdom, Sealed in Gold")
                    .font(.subheadline)
                    .foregroundStyle(MiTheme.brandGold)
                Text("100% Private. Zero Account Required.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Start Writing", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .tint(MiTheme.royalNavy)
            }
        }
        .tabViewStyle(.page)
    }

    private func onboardingPage(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(MiTheme.brandGold)
            Text(title).font(.title2.bold())
            Text(subtitle).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
        }
    }
}
