import SwiftUI
import AppKit
import Sparkle

@main
struct DeChaffApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject var ytManager = YtDlpManager()
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(ytManager)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    ytManager.cleanupTempFiles()
                }
                .onAppear {
                    ProcessingModel.requestNotificationPermission()
                    DeChaffShortcuts.updateAppShortcutParameters()
                }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { url in
                    if url.isFileURL {
                        NSDocumentController.shared.noteNewRecentDocumentURL(url)
                        NotificationCenter.default.post(name: .openAudioFile, object: url)
                    } else if url.scheme == "dechaff",
                              url.host == "download",
                              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                              let sourceURL = components.queryItems?.first(where: { $0.name == "url" })?.value,
                              !sourceURL.isEmpty {
                        NSApp.activate(ignoringOtherApps: true)
                        NotificationCenter.default.post(name: .downloadFromURL, object: sourceURL)
                    } else if url.scheme == "dechaff", url.host == "open-plan" {
                        // Sent by the MCP server's open_in_dechaff tool; the plan itself is in the shared file.
                        let step = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                            .queryItems?.first(where: { $0.name == "step" })?.value
                        NSApp.activate(ignoringOtherApps: true)
                        NotificationCenter.default.post(name: .openEpisodePlan, object: step)
                    }
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .windowResizability(.contentMinSize)
        .defaultSize(width: 760, height: 640)
        .commands {
            DechaffCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updater.updater.checkForUpdates()
                }
            }
        }

        Window("Transcribe Past Sermons", id: "back-catalogue") {
            BackCatalogueView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 560, height: 460)

        Settings {
            SettingsView()
                .environmentObject(ytManager)
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the window mid-run must not kill the encode
        MainActor.assumeIsolated { !ProcessingModel.isAnyProcessing && !BackCatalogueModel.shared.isRunning }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let processing = MainActor.assumeIsolated { ProcessingModel.isAnyProcessing }
        let transcribing = MainActor.assumeIsolated { BackCatalogueModel.shared.isRunning }
        if transcribing && !processing {
            let alert = NSAlert()
            alert.messageText = "Transcribing past sermons"
            alert.informativeText = "DeChaff is transcribing past sermons for Lampstand. If you quit, the sermon it's on is "
                + "started again next time; the ones already sent are kept."
            alert.addButton(withTitle: "Keep Going")
            alert.addButton(withTitle: "Quit Anyway")
            return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
        }
        guard processing else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Processing in progress"
        alert.informativeText = "DeChaff is still processing your sermon. Quitting now will discard the unfinished file."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Processing")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

extension Notification.Name {
    static let openAudioFile   = Notification.Name("openAudioFile")
    static let downloadFromURL = Notification.Name("downloadFromURL")
    static let openEpisodePlan = Notification.Name("openEpisodePlan")
}
