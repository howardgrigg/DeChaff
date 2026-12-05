import SwiftUI

// MARK: - Focused values for connecting commands to ContentView state

struct FocusedModelKey: FocusedValueKey {
    typealias Value = ProcessingModel
}

struct FocusedStepKey: FocusedValueKey {
    typealias Value = Binding<Int>
}

struct FocusedActionsKey: FocusedValueKey {
    typealias Value = AppActions
}

struct FocusedUndoManagerKey: FocusedValueKey {
    typealias Value = UndoManager
}

struct FocusedTextInputKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var processingModel: ProcessingModel? {
        get { self[FocusedModelKey.self] }
        set { self[FocusedModelKey.self] = newValue }
    }
    var currentStep: Binding<Int>? {
        get { self[FocusedStepKey.self] }
        set { self[FocusedStepKey.self] = newValue }
    }
    var appActions: AppActions? {
        get { self[FocusedActionsKey.self] }
        set { self[FocusedActionsKey.self] = newValue }
    }
    var windowUndoManager: UndoManager? {
        get { self[FocusedUndoManagerKey.self] }
        set { self[FocusedUndoManagerKey.self] = newValue }
    }
    /// True while a text field/view has keyboard focus — used to disable
    /// single-key menu shortcuts so they don't swallow typing.
    var isTextInputFocused: Bool? {
        get { self[FocusedTextInputKey.self] }
        set { self[FocusedTextInputKey.self] = newValue }
    }
}

/// Bundles callbacks that commands can invoke on ContentView.
struct AppActions {
    var openFile: () -> Void
    var addChapter: () -> Void
    var excludeSelection: () -> Void
    var startProcessing: () -> Void
}

// MARK: - Menu commands

struct DechaffCommands: Commands {
    @FocusedValue(\.processingModel) var model
    @FocusedValue(\.currentStep) var step
    @FocusedValue(\.appActions) var actions
    @FocusedValue(\.windowUndoManager) var windowUndoManager
    @FocusedValue(\.isTextInputFocused) var isTextInputFocused
    @Environment(\.openWindow) private var openWindow

    /// Single-key shortcuts must be inert while the user is typing in a text field.
    private var textEditing: Bool { isTextInputFocused == true }

    var body: some Commands {
        // Replace File > New with Open
        CommandGroup(replacing: .newItem) {
            Button("Open Audio File…") {
                actions?.openFile()
            }
            .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("Transcribe Past Sermons for Lampstand…") {
                openWindow(id: "back-catalogue")
            }
        }

        // Playback menu (JKL shuttle control)
        CommandMenu("Playback") {
            Button("Play / Pause") {
                model?.togglePlayback()
            }
            .keyboardShortcut("k", modifiers: [])
            .disabled(model?.inputURL == nil || !isPlaybackStep || textEditing)


            Divider()

            Button("Scrub Back 5s") {
                guard let m = model else { return }
                m.seekPlayback(to: max(0, m.playback.playheadSeconds - 5))
            }
            .keyboardShortcut("j", modifiers: [])
            .disabled(model?.inputURL == nil || !isPlaybackStep || textEditing)

            Button("Scrub Forward 5s") {
                guard let m = model else { return }
                m.seekPlayback(to: min(m.inputDuration, m.playback.playheadSeconds + 5))
            }
            .keyboardShortcut("l", modifiers: [])
            .disabled(model?.inputURL == nil || !isPlaybackStep || textEditing)

            Divider()

            Button("Scrub Back 5s ←") {
                guard let m = model else { return }
                m.seekPlayback(to: max(0, m.playback.playheadSeconds - 5))
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(model?.inputURL == nil || !isPlaybackStep || textEditing)

            Button("Scrub Forward 5s →") {
                guard let m = model else { return }
                m.seekPlayback(to: min(m.inputDuration, m.playback.playheadSeconds + 5))
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(model?.inputURL == nil || !isPlaybackStep || textEditing)
        }

        // Markers menu
        CommandMenu("Markers") {
            Button("Set Trim In") {
                guard let m = model else { return }
                let oldIn = m.trimInSeconds, oldOut = m.trimOutSeconds
                m.trimInSeconds = min(m.playback.playheadSeconds, m.trimOutSeconds - 0.5)
                registerTrimUndo(model: m, oldIn: oldIn, oldOut: oldOut)
            }
            .keyboardShortcut("i", modifiers: [])
            .disabled(model?.inputURL == nil || step?.wrappedValue != 1 || textEditing)

            Button("Set Trim Out") {
                guard let m = model else { return }
                let oldIn = m.trimInSeconds, oldOut = m.trimOutSeconds
                m.trimOutSeconds = max(m.playback.playheadSeconds, m.trimInSeconds + 0.5)
                registerTrimUndo(model: m, oldIn: oldIn, oldOut: oldOut)
            }
            .keyboardShortcut("o", modifiers: [])
            .disabled(model?.inputURL == nil || step?.wrappedValue != 1 || textEditing)

            Divider()

            // Keyboard (and VoiceOver) route to a selection, which otherwise needs a shift-drag.
            Button("Set Selection Start") {
                guard let m = model else { return }
                let t = m.playback.playheadSeconds
                m.selectionStart = t
                if m.selectionEnd < t { m.selectionEnd = t }
            }
            .keyboardShortcut("[", modifiers: [])
            .disabled(model?.inputURL == nil || step?.wrappedValue != 1 || textEditing)

            Button("Set Selection End") {
                guard let m = model else { return }
                let t = m.playback.playheadSeconds
                if t < m.selectionStart {
                    m.selectionEnd = m.selectionStart
                    m.selectionStart = t
                } else {
                    m.selectionEnd = t
                }
            }
            .keyboardShortcut("]", modifiers: [])
            .disabled(model?.inputURL == nil || step?.wrappedValue != 1 || textEditing)

            Button("Exclude Selection") {
                actions?.excludeSelection()
            }
            .keyboardShortcut("x", modifiers: [])
            .disabled(model?.hasSelection != true || step?.wrappedValue != 1 || textEditing)

            Button("Clear Selection") {
                model?.clearSelection()
            }
            // Escape doubles as Cancel during processing — stay out of its way.
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(model?.hasSelection != true || step?.wrappedValue != 1
                      || textEditing || model?.isProcessing == true)

            Divider()

            Button("Add Chapter Marker") {
                actions?.addChapter()
            }
            .keyboardShortcut("m", modifiers: [])
            .disabled(model?.inputURL == nil || step?.wrappedValue != 3 || textEditing)
        }

        // Navigate menu
        CommandMenu("Navigate") {
            Button("Load") { step?.wrappedValue = 0 }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model?.isProcessing == true || model?.isDone == true)
            Button("Trim") { step?.wrappedValue = 1 }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model?.isProcessing == true || model?.isDone == true)
            Button("Info") { step?.wrappedValue = 2 }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model?.isProcessing == true || model?.isDone == true)
            Button("Chapters") { step?.wrappedValue = 3 }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(model?.isProcessing == true || model?.isDone == true)
            Button("Output") { step?.wrappedValue = 4 }
                .keyboardShortcut("5", modifiers: .command)
                .disabled(model?.isProcessing == true || model?.isDone == true)
        }

        // Processing
        CommandGroup(after: .newItem) {
            Divider()
            Button("Process") {
                actions?.startProcessing()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model?.inputURL == nil || model?.isProcessing == true)
        }
    }

    private var isPlaybackStep: Bool {
        guard let s = step?.wrappedValue else { return false }
        return s == 1 || s == 3
    }

    private func registerTrimUndo(model m: ProcessingModel, oldIn: Double, oldOut: Double) {
        guard let um = windowUndoManager else { return }
        let newIn = m.trimInSeconds, newOut = m.trimOutSeconds
        um.registerUndo(withTarget: m) { m in
            m.trimInSeconds = oldIn; m.trimOutSeconds = oldOut
            um.registerUndo(withTarget: m) { m in
                m.trimInSeconds = newIn; m.trimOutSeconds = newOut
            }
            um.setActionName("Trim")
        }
        um.setActionName("Trim")
    }
}
