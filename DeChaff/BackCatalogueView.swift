import SwiftUI
import AppKit
import DeChaffCore

/// Runs the one-off job that transcribes Lampstand's past sermons, in the app.
@MainActor
final class BackCatalogueModel: ObservableObject {
    static let shared = BackCatalogueModel()

    @Published private(set) var status = BackCatalogueTranscriber.Status()
    @Published private(set) var isRunning = false
    @Published private(set) var skipped = BackCatalogueTranscriber.skipList()
    @Published var trialOnly = true
    @Published var error: String?

    private var task: Task<Void, Never>?
    private var runner: BackCatalogueTranscriber?

    func start(connection: LampstandConnection) {
        guard !isRunning, let client = connection.client else { return }
        error = nil
        status = .init()
        let runner = BackCatalogueTranscriber(client: client, limit: trialOnly ? 2 : nil)
        self.runner = runner
        isRunning = true
        task = Task {
            do {
                _ = try await runner.run { s in Task { @MainActor in self.status = s; self.skipped = BackCatalogueTranscriber.skipList() } }
            } catch let e as LampstandError where e.needsReconnect {
                connection.forget(because: e.localizedDescription)
                error = e.localizedDescription
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
            status = runner.snapshot
            skipped = BackCatalogueTranscriber.skipList()
            isRunning = false
            self.runner = nil
            task = nil
        }
    }

    func stopAfterCurrent() { runner?.stopAfterCurrent() }

    func stopNow() { task?.cancel() }

    func retrySkipped() {
        BackCatalogueTranscriber.clearSkipList()
        skipped = []
    }
}

struct BackCatalogueView: View {
    @ObservedObject var model = BackCatalogueModel.shared
    @ObservedObject var connection = LampstandConnection.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Transcribe Past Sermons").font(.title2.bold())
            Text("Finds the sermons in Lampstand with no transcript, newest first, then downloads, transcribes and sends "
                 + "each one back. Only the transcript changes. It takes a few minutes a sermon, so leave it running "
                 + "overnight; DeChaff keeps the Mac awake (keep it plugged in with the lid open). You can stop and "
                 + "start again at any time: it carries on where it left off.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !connection.isConnected {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text("Connect DeChaff to Lampstand first, in Settings → Lampstand.")
                    SettingsLink { Text("Open Settings") }
                }
            } else if model.isRunning {
                running
            } else {
                controls
            }

            if let error = model.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let finished = model.status.finished, !model.isRunning {
                Label(finished, systemImage: "checkmark.circle").fixedSize(horizontal: false, vertical: true)
            }
            failures
            Spacer(minLength: 0)
            footer
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420, alignment: .topLeading)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("How many", selection: $model.trialOnly) {
                Text("Just 2, to try it").tag(true)
                Text("All of them").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Spacer()
            Button { model.start(connection: connection) } label: {
                Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var running: some View {
        let s = model.status
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(s.done) done this run" + (s.left.map { " · \($0) left" } ?? "")
                     + (s.failures.isEmpty ? "" : " · \(s.failures.count) failed"))
                    .font(.headline).monospacedDigit()
                Spacer()
                if s.stopping {
                    Text("Stopping after this sermon…").foregroundStyle(.secondary)
                    Button("Stop Now") { model.stopNow() }
                        .help("Stops at once; the sermon in hand is done again next time")
                } else {
                    Button("Stop After This Sermon") { model.stopAfterCurrent() }
                }
            }
            if let c = s.current {
                Text(c.label).lineLimit(1).truncationMode(.tail)
                ProgressView(value: s.progress) { Text(s.stage).font(.caption).foregroundStyle(.secondary) }
            } else {
                ProgressView { Text(s.stage).font(.caption).foregroundStyle(.secondary) }
                    .progressViewStyle(.linear)
            }
        }
    }

    @ViewBuilder private var failures: some View {
        if !model.status.failures.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Failed this run").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.status.failures) { f in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.item.label).font(.subheadline)
                                Text(f.reason).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
        }
    }

    private var footer: some View {
        HStack {
            if !model.skipped.isEmpty {
                Text("\(model.skipped.count) sermon\(model.skipped.count == 1 ? " is" : "s are") on the skip list.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Try Them Again") { model.retrySkipped() }
                    .controlSize(.small)
                    .disabled(model.isRunning)
                    .help("Clears the skip list so the next run tries those sermons again")
            }
            Spacer()
            Button("Show Log") {
                let url = BackCatalogueTranscriber.logURL
                if FileManager.default.fileExists(atPath: url.path) {
                    NSWorkspace.shared.open(url)
                } else {
                    NSWorkspace.shared.open(BackCatalogueTranscriber.folder)
                }
            }
            .controlSize(.small)
        }
    }
}
