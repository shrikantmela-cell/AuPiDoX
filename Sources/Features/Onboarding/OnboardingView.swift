import DesignSystem
import SwiftUI

public struct OnboardingView: View {
    public let onFinish: () -> Void

    public init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    public var body: some View {
        TabView {
            onboardingPage(
                icon: "note.text",
                title: "Zero-Clutter Notes",
                subtitle: "Launch straight into writing with instant search and checklists."
            )
            onboardingPage(
                icon: "lock.shield",
                title: "Fortress Secret Vault",
                subtitle: "AES-256-GCM encryption with isolated RAM-only Vault Search."
            )
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal").font(.largeTitle)
                Text("100% Private. Zero Account Required.").font(.title2.bold())
                Button("Start Writing", action: onFinish).buttonStyle(.borderedProminent)
            }
        }
        .tabViewStyle(.page)
    }

    private func onboardingPage(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(MiTheme.accentAmber)
            Text(title).font(.title2.bold())
            Text(subtitle).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
        }
    }
}
