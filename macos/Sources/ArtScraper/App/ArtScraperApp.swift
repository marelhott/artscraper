import AppKit
import SwiftUI

@main
struct ArtScraperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("ArtScraper", id: "main") {
            ContentView(store: store)
                .frame(minWidth: 1040, minHeight: 680)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Spustit hledání") { store.startSearch() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!store.canSearch)
                Button("Vybrat vše") { store.selectAll() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(store.results.isEmpty)
            }
        }

        Settings {
            SettingsView(store: store)
                .frame(width: 520, height: 430)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // AsyncImage jde přes URLSession.shared — výchozí cache (pár MB) se
        // u stovek náhledů okamžitě vyčerpá a obrázky se stahují při každém
        // scrollu znovu. 128 MB RAM / 1 GB disk drží celé sezení.
        URLCache.shared = URLCache(
            memoryCapacity: 128 * 1024 * 1024,
            diskCapacity: 1024 * 1024 * 1024
        )
    }
}
