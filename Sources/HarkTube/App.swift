import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Task { @MainActor in await AppState.shared.boot() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.tunnel.stop()
    }
}

@main
struct HarkTubeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        WindowGroup("HarkTube", id: "main") {
            RootView()
                .environmentObject(state)
                .environment(\.layoutDirection, .rightToLeft)
                .frame(minWidth: 900, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            MenuBarView().environmentObject(state)
        } label: {
            Image(systemName: state.jobs.contains { $0.state == .uploading || $0.state == .downloading } ? "arrow.up.circle.fill" : "play.rectangle.fill")
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) var openWindow

    var body: some View {
        Text("HarkTube — \(state.tunnelURL != nil ? "آنلاین" : "آفلاین")")
        if let ch = state.defaultChannel { Text("کانال: \(ch.title)") }
        let active = state.jobs.filter { [.queued, .downloading, .uploading, .finishing].contains($0.state) }
        if !active.isEmpty {
            Divider()
            ForEach(active) { j in Text("\(j.title) — \(Int(j.progress * 100))٪") }
        }
        Divider()
        Button("باز کردن HarkTube") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("کپی پیام اتصال هارک") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(state.harkSetupMessage, forType: .string)
        }
        Divider()
        Button("خروج") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
