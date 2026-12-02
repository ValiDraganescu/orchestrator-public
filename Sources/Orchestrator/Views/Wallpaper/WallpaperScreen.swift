import SwiftUI
import OrchestratorCore
import OrchestratorShared
import OrchestratorUI

/// The Wallpaper tab: the switch for the live wallpaper and every control
/// the helper offers for the wallpaper on screen (`WallpaperController`,
/// `WallpaperWire.State`). It took the place of the standalone app's menu
/// bar item.
struct WallpaperScreen: View {
    @ObservedObject private var wallpaper = WallpaperController.shared
    /// The saved scene the user asked to delete (the dialog sits here, not on its row).
    @State private var deleting: WallpaperDeletion?

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentSheet()
                .padding([.horizontal, .bottom], AppShellTokens.paddingM)
                .scrollsUnderFloatingBars()
        }
        .onAppear { wallpaper.checkStandalone() }
        .confirmationDialog("Delete the scene “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Scene", role: .destructive) {
                if let deleting { wallpaper.send(deleting.commandID, deleting.name) }
                deleting = nil
            }
        } message: {
            Text("The saved scene is removed. The wallpaper on screen stays as it is.")
        }
    }

    private var header: some View {
        HStack(spacing: AppShellTokens.paddingM) {
            HStack(alignment: .firstTextBaseline, spacing: AppShellTokens.paddingM) {
                Text("Wallpaper")
                    .scaledFont(.system(size: 20, weight: .bold))
                Text(status)
                    .scaledFont(.system(size: 12))
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
            Spacer(minLength: 0)
            if let state = wallpaper.state {
                Button(state.paused ? "Resume" : "Pause") { wallpaper.setPaused(!state.paused) }
                    .buttonStyle(.glass)
                    .help(state.paused ? "Let the wallpaper move again" : "Hold the wallpaper still")
            }
            Toggle("Live Wallpaper", isOn: Binding(get: { wallpaper.enabled }, set: { wallpaper.setEnabled($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(wallpaper.enabled ? "Switch the live wallpaper off" : "Switch the live wallpaper on")
        }
        .padding(.horizontal, 28)
        .padding(.top, AppShellTokens.paddingS)
        .padding(.bottom, AppShellTokens.paddingM)
    }

    private var status: String {
        switch wallpaper.phase {
        case .off: return "Off"
        case .starting: return "Starting…"
        case .running: return wallpaper.state?.paused == true ? "Paused" : "On every desktop"
        case .failed: return "Stopped"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch wallpaper.phase {
        case .off:
            VStack(spacing: AppShellTokens.paddingXL) {
                if wallpaper.standalonePresent { WallpaperStandaloneBanner(wallpaper: wallpaper).padding(AppShellTokens.paddingXL) }
                EmptyState(
                    icon: "water.waves",
                    iconSize: 40,
                    iconColor: Color.secondary.opacity(0.45),
                    title: "The Live Wallpaper Is Off",
                    message: "Switch it on to draw a moving wallpaper on every desktop of this Mac: particle flows, galaxies and nebulae, Lenia creatures, a reef aquarium or a sea floor."
                ) {
                    Button("Switch On") { wallpaper.setEnabled(true) }
                        .buttonStyle(.glassProminent)
                }
            }
        case .starting:
            VStack(spacing: AppShellTokens.paddingL) {
                ProgressView()
                Text("Starting the wallpaper…")
                    .scaledFont(.callout)
                    .foregroundStyle(AppShellTokens.secondaryInk)
            }
        case .failed(let why):
            EmptyState(icon: "exclamationmark.triangle", iconSize: 40, iconColor: AppShellTokens.warningDot,
                       title: "The Wallpaper Is Not Running", message: why) {
                Button("Try Again") { wallpaper.retry() }
                    .buttonStyle(.glass)
            }
        case .running:
            if let state = wallpaper.state {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppShellTokens.paddingXXL) {
                        if wallpaper.standalonePresent { WallpaperStandaloneBanner(wallpaper: wallpaper) }
                        if let notice = state.notice {
                            Label(notice, systemImage: "exclamationmark.triangle")
                                .scaledFont(.callout)
                                .foregroundStyle(AppShellTokens.warningDot)
                        }
                        ForEach(state.sections) { section in
                            WallpaperSectionView(section: section, send: { wallpaper.send($0, $1) }, delete: { deleting = $0 })
                        }
                    }
                    .padding(AppShellTokens.paddingXXL)
                    .frame(maxWidth: 860, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// A saved scene about to be deleted: the command that deletes it and its name.
struct WallpaperDeletion: Equatable {
    var commandID: String
    var name: String
}

/// Shown while the standalone Flow Wallpaper app is still on this Mac: two
/// wallpapers would draw on the same desktops.
struct WallpaperStandaloneBanner: View {
    @ObservedObject var wallpaper: WallpaperController

    var body: some View {
        HStack(alignment: .top, spacing: AppShellTokens.paddingL) {
            Image(systemName: "exclamationmark.triangle")
                .scaledFont(.system(size: 15, weight: .medium))
                .foregroundStyle(AppShellTokens.warningDot)
            VStack(alignment: .leading, spacing: 2) {
                Text("The standalone Flow Wallpaper is still on this Mac")
                    .scaledFont(.system(size: 13, weight: .semibold))
                Text("It draws its own wallpaper on the same desktops and starts at login. Stopping it here quits it and moves its login item to the Trash; its app and settings stay.")
                    .scaledFont(.caption)
                    .foregroundStyle(AppShellTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AppShellTokens.paddingL)
            Button("Stop It") { wallpaper.retireStandalone() }
        }
        .padding(AppShellTokens.paddingL)
        .frame(maxWidth: 860, alignment: .leading)
        .background(AppShellTokens.panelBackground, in: RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppShellTokens.radiusCard, style: .continuous).stroke(AppShellTokens.cardStroke, lineWidth: AppShellTokens.cardStrokeWidth))
    }
}
