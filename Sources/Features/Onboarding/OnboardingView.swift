import DesignSystem
import SwiftUI

public struct OnboardingView: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @AppStorage("aupidox.hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var currentPage = 0
    private let onComplete: () -> Void

    public init(onComplete: @escaping () -> Void = {}) {
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(spacing: 20) {
            HStack {
                Spacer()
                Button("Skip") {
                    completeOnboarding()
                }
                .accessibilityLabel("Skip Onboarding")
            }
            .padding(.horizontal)

            TabView(selection: $currentPage) {
                onboardingSlide(
                    title: "Zero-Clutter Notes",
                    subtitle: "Instant launch into distraction-free writing, checklists, and paper tints.",
                    symbol: "note.text"
                ).tag(0)
                onboardingSlide(
                    title: "Isolated Secret Vault",
                    subtitle: "Pull down to unlock AES-256-GCM encrypted notes with Face ID, PIN, or Decoy PIN.",
                    symbol: "lock.shield.fill"
                ).tag(1)
                onboardingSlide(
                    title: "Privacy-First On-Device AI",
                    subtitle: "Voice structuring, OCR, and semantic search run locally with zero tracking.",
                    symbol: "sparkles"
                ).tag(2)
            }
            #if os(iOS)
            .tabViewStyle(.page)
            #endif

            Button(currentPage < 2 ? "Continue" : "Get Started") {
                if currentPage < 2 {
                    withAnimation { currentPage += 1 }
                } else {
                    completeOnboarding()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(MiTheme.royalNavy)
            .padding(.bottom, 24)
            .accessibilityLabel(currentPage < 2 ? "Continue Onboarding" : "Finish Onboarding")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AuPiDoX Onboarding (\(layoutDirection == .rightToLeft ? "RTL" : "LTR"))")
    }

    private func onboardingSlide(title: String, subtitle: String, symbol: String) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image("AuPiDoXLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Image(systemName: symbol)
                    .font(.largeTitle)
                    .foregroundStyle(MiTheme.brandGold)
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding(.vertical, 32)
        }
    }

    private func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: "aupidox.hasCompletedOnboarding")
        hasCompletedOnboarding = true
        onComplete()
    }
}
