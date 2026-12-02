import OrchestratorCore
import OrchestratorUI
import SwiftUI

/// The first-launch tour: what each feature is, a switch to leave it out,
/// then the setup of what the chosen features need. Every choice can be
/// changed later in Settings ▸ Features.
struct WelcomeSheet: View {
    @ObservedObject private var features = FeatureSettings.shared
    @State private var slideID = WelcomeSlide.intro.id
    let onClose: () -> Void

    static let size = CGSize(width: 820, height: 600)
    static let heroHeight: CGFloat = 350

    private var slides: [WelcomeSlide] { WelcomeDeck.slides(disabled: features.disabled) }
    private var index: Int { slides.firstIndex { $0.id == slideID } ?? 0 }
    private var slide: WelcomeSlide { slides[index] }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(slide.id)
                .transition(.opacity)
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(AppShellTokens.popoverBackground, in: Rectangle())
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private var content: some View {
        switch slide {
        case .intro:
            WelcomeTextSlide(symbol: "sparkles", title: "Welcome to Orchestrator",
                             text: "Terminals and coding agents per project, with a few tools around them. The next slides show each one. Keep what you want and switch off the rest: you can change your mind in Settings ▸ Features.")
        case .feature(let feature, let page):
            WelcomeFeatureSlide(feature: feature, pageIndex: page)
        case .tools:
            WelcomeToolsSlide()
        case .voice:
            WelcomeVoiceSlide()
        case .finish:
            WelcomeFinishSlide()
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if slide != .finish {
                Button("Skip the tour") { onClose() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .scaledFont(.callout)
            }
            Spacer()
            Text("\(index + 1) of \(slides.count)")
                .scaledFont(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("Back") { go(-1) }
                .disabled(index == 0)
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(slide == .finish ? "Start" : "Continue") {
                if slide == .finish { onClose() } else { go(1) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func go(_ step: Int) {
        let next = min(max(index + step, 0), slides.count - 1)
        withAnimation(.easeInOut(duration: 0.2)) { slideID = slides[next].id }
    }
}

/// A feature's page: the zoomed screenshot, the text, and on every page the
/// switch that keeps the feature or leaves it out.
struct WelcomeFeatureSlide: View {
    let feature: AppFeature
    let pageIndex: Int
    @ObservedObject private var features = FeatureSettings.shared

    private var pages: [WelcomePage] { WelcomeDeck.pages(for: feature) }
    private var page: WelcomePage { pages[min(pageIndex, pages.count - 1)] }

    var body: some View {
        VStack(spacing: 0) {
            WelcomeHero(image: page.image, focus: page.focus, symbol: feature.icon)
                .frame(height: WelcomeSheet.heroHeight)
                .opacity(features.isOn(feature) ? 1 : 0.45)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label(feature.title, systemImage: feature.icon)
                            .scaledFont(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        if pages.count > 1, features.isOn(feature) {
                            Text("\(pageIndex + 1) / \(pages.count)")
                                .scaledFont(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(page.title)
                        .scaledFont(.system(size: 22, weight: .semibold))
                    Text(page.body)
                        .scaledFont(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                featureSwitch
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
        }
    }

    @ViewBuilder
    private var featureSwitch: some View {
        if feature.isRequired {
            Label("Always on", systemImage: "lock.fill")
                .scaledFont(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        } else {
            VStack(alignment: .trailing, spacing: 6) {
                Toggle("Use \(feature.title)", isOn: Binding(get: { features.isOn(feature) },
                                                             set: { features.set(feature, on: $0) }))
                    .toggleStyle(.switch)
                    .scaledFont(.system(size: 13, weight: .medium))
                Text(features.isOn(feature) ? "On" : "Off: left out of the app")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
    }
}

/// The picture of a slide. It starts on the whole screenshot and moves in on
/// `focus` once (a one-shot animation; nothing loops). With no picture in the
/// bundle it draws the feature's symbol instead.
struct WelcomeHero: View {
    let image: String
    let focus: CGRect
    let symbol: String
    @State private var zoomed = false

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.size
            ZStack {
                LinearGradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.08)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let picture = WelcomeArt.image(image) {
                    let shown = Self.fitted(picture.size, in: CGSize(width: frame.width - 56, height: frame.height - 48))
                    let scale = zoomed ? Self.zoom(for: focus, shown: shown, frame: frame) : 1
                    Image(nsImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: shown.width, height: shown.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
                        .scaleEffect(scale)
                        .offset(x: zoomed ? (0.5 - focus.midX) * shown.width * scale : 0,
                                y: zoomed ? (0.5 - focus.midY) * shown.height * scale : 0)
                } else {
                    Image(systemName: symbol)
                        .scaledFont(.system(size: 96, weight: .light))
                        .foregroundStyle(Color.accentColor.opacity(0.75))
                }
            }
            .frame(width: frame.width, height: frame.height)
            .clipped()
        }
        .onAppear {
            guard focus.width < 0.999 || focus.height < 0.999 else { return }
            withAnimation(.easeInOut(duration: 0.9).delay(0.25)) { zoomed = true }
        }
    }

    static func fitted(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// How much the picture grows so `focus` fills the frame, with a margin.
    static func zoom(for focus: CGRect, shown: CGSize, frame: CGSize) -> CGFloat {
        let width = max(focus.width * shown.width, 1), height = max(focus.height * shown.height, 1)
        return max(1, min((frame.width - 40) / width, (frame.height - 32) / height))
    }
}

/// A slide that is text only (the first one).
struct WelcomeTextSlide: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: symbol)
                .scaledFont(.system(size: 64, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text(title).scaledFont(.system(size: 30, weight: .semibold))
            Text(text)
                .scaledFont(.system(size: 15))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
            Spacer()
        }
        .padding(28)
    }
}

/// The last slide: what is on, what is off, and where to change it.
struct WelcomeFinishSlide: View {
    @ObservedObject private var features = FeatureSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("You are set").scaledFont(.system(size: 26, weight: .semibold))
            Text("This is what the app starts with. Change any of it in Settings ▸ Features, where you can also open this tour again.")
                .scaledFont(.system(size: 14))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
                ForEach(WelcomeDeck.features) { feature in
                    HStack(spacing: 10) {
                        Image(systemName: feature.icon).frame(width: 22)
                        Text(feature.title).scaledFont(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(features.isOn(feature) ? "On" : "Off")
                            .scaledFont(.caption)
                            .foregroundStyle(features.isOn(feature) ? AppShellTokens.successDot : .secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .opacity(features.isOn(feature) ? 1 : 0.6)
                }
            }
            Spacer()
        }
        .padding(28)
    }
}
