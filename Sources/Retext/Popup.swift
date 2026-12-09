import AppKit
import Carbon.HIToolbox
import Combine
import RetextCore
import SwiftUI

@MainActor
final class PopupModel: ObservableObject {
    enum Phase: Equatable {
        case menu
        case working(String)
        case done
        case message(String, isError: Bool, hint: String? = nil, symbol: String = "text.cursor")
        /// The result with its changes marked, before it replaces the selection ("Preview before replacing").
        case preview([TextDiff.Segment])
    }

    @Published var phase = Phase.menu
    @Published var actions: [CustomAction] = []
    /// nil = the instruction field; otherwise the highlighted action button.
    @Published var selected: Int?
    @Published var instruction = ""
    /// This run's level: the default level each time the bar opens; Up/Down change it.
    @Published var level = Level.medium
    @Published var above = false
    weak var field: NSTextField?
    /// The pointer's position when the bar opened or folded: a button that moves under a still pointer isn't highlighted.
    var stillPointer: CGPoint?

    /// A longer instruction gets the bar's whole first line; the actions and level move to a second line below it.
    static let wideAfter = 40
    var isWide: Bool { instruction.count > Self.wideAfter }
}

/// AppKit text field: it takes first responder reliably inside the non-activating panel.
struct InstructionField: NSViewRepresentable {
    @ObservedObject var model: PopupModel

    func makeNSView(context: Context) -> CaretField {
        let field = CaretField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "Instruction"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        model.field = field
        return field
    }

    func updateNSView(_ field: CaretField, context: Context) {
        if field.stringValue != model.instruction { field.stringValue = model.instruction }
    }

    /// The offered width, never the text's: NSTextField's intrinsic width grows with its text and would push the field
    /// (and its cursor) past the capsule. Its own height, so SwiftUI centres the line in the capsule.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: CaretField, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0
        return CGSize(width: width, height: field.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: PopupModel
        init(model: PopupModel) { self.model = model }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            MainActor.assumeIsolated { model.instruction = field.stringValue }
        }
    }
}

/// A text field that edits with its own TextKit 1 editor and keeps the cursor 2 pt inside its right edge.
/// The window's shared TextKit 2 editor sizes itself to the text's width without the 2 pt the text starts at, so once
/// the text scrolls, the end of the last letter and the cursor fall outside the editor and are not drawn. A SwiftUI
/// TextField uses the same TextKit 2 editor and cuts the same way.
final class CaretField: NSTextField {
    private let editor: NSTextView = {
        let editor = NSTextView(usingTextLayoutManager: false)
        editor.isFieldEditor = true
        return editor
    }()

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    final class Cell: NSTextFieldCell {
        override func fieldEditor(for controlView: NSView) -> NSTextView? { (controlView as? CaretField)?.editor }
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        showCaret()
    }

    /// The editor keeps the scroll offset of the old width when the bar resizes the field (the two-line switch).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        showCaret()
    }

    /// AppKit scrolls only once the cursor has left the editor, which can leave it on the very edge.
    private func showCaret() {
        guard let editor = currentEditor() as? NSTextView, let layout = editor.layoutManager, let container = editor.textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: editor.selectedRange(), actualCharacterRange: nil)
        editor.scrollToVisible(layout.boundingRect(forGlyphRange: glyphs, in: container).insetBy(dx: -2, dy: 0))
    }
}

struct PopupView: View {
    enum PreviewChoice { case replace, discard, copy }

    @ObservedObject var model: PopupModel
    let pick: (Int) -> Void
    let choose: (PreviewChoice) -> Void
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer {
            Group {
                switch model.phase {
                case .menu: menu
                case .working(let progress): status(progress, hint: "esc") { ProgressView().controlSize(.small) }
                case .done: status("Replaced", hint: "⌘Z to undo") { symbol("checkmark.circle.fill", .green) }
                case .message(let text, let isError, let hint, let name):
                    status(text, hint: hint) { symbol(isError ? "exclamationmark.triangle.fill" : name, isError ? .orange : .secondary) }
                case .preview(let segments): preview(segments)
                }
            }
            // 16 is a capsule at the bar's 32 pt height, so one shape grows smoothly into the two-line bar.
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: isPreview ? 18 : 16))
            .glassEffectID("pill", in: glass)
            // Inside the container: aligned there, the glass stays on the selection's side while the panel is wider than
            // it mid-animation (the container itself centres its content).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.above ? .bottomLeading : .topLeading)
        }
        .font(.body)
        .padding(PopupController.margin)
        .animation(.smooth(duration: 0.25), value: model.phase)
        // The field grows to the whole first line and the actions slide down to the second.
        .animation(.smooth(duration: 0.4), value: model.isWide)
    }

    private var isPreview: Bool {
        if case .preview = model.phase { true } else { false }
    }

    /// The result with added words highlighted and removed ones struck through; scrolls past `maxHeight`.
    private func preview(_ segments: [TextDiff.Segment]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(Self.marked(segments))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .accessibilityLabel(Self.spoken(segments))
            HStack(spacing: 14) {
                // Not focusable, so Return and Space stay with the panel's key handling. The key glyphs are visual only.
                // The default choice: the bar's highlighted-action look, the same whether or not the panel is key.
                Button { choose(.replace) } label: {
                    Text("↩ Replace")
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(Color.accentColor))
                        .contentShape(Capsule())
                }
                .accessibilityLabel("Replace")
                Button { choose(.discard) } label: { Text("esc Discard") }
                    .accessibilityLabel("Discard")
                Button { choose(.copy) } label: { Text("⌘C Copy") }
                    .accessibilityLabel("Copy")
            }
            .buttonStyle(.plain)
            .focusable(false)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 440)
    }

    /// "Result with 2 changes: …": a change is a run of removed and added text between unchanged text.
    static func spoken(_ segments: [TextDiff.Segment]) -> String {
        let changes = segments.indices.filter { segments[$0].kind != .equal && ($0 == 0 || segments[$0 - 1].kind == .equal) }.count
        let text = segments.filter { $0.kind != .deleted }.map(\.text).joined()
        return "Result with \(changes) \(changes == 1 ? "change" : "changes"): \(text)"
    }

    static func marked(_ segments: [TextDiff.Segment]) -> AttributedString {
        segments.reduce(into: AttributedString()) { out, segment in
            var part = AttributedString(segment.text)
            switch segment.kind {
            case .equal: break
            case .inserted:
                part.backgroundColor = Color.green.opacity(0.28)
            case .deleted:
                part.strikethroughStyle = .single
                part.foregroundColor = Color.red.opacity(0.8)
            }
            out += part
        }
    }

    /// One line; with a long instruction, the field takes the first line and the actions a second one, as wide as they
    /// need. AnyLayout keeps the field the same view across the switch, so it keeps the keyboard and the cursor.
    private var menu: some View {
        let wide = model.isWide
        let layout = wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            InstructionField(model: model)
                .padding(.leading, 8)
                .padding(.trailing, wide ? 26 : 8)
                .frame(width: wide ? nil : 104, height: 24)
                // minWidth: with few or no actions, the two-line field is never narrower than the one-line one.
                .frame(minWidth: wide ? 104 : nil, maxWidth: wide ? .infinity : nil)
                .background(Capsule().fill(Color.primary.opacity(model.selected == nil ? 0.08 : 0.04)))
                .overlay(alignment: .trailing) { if wide { clearButton } }
            // A new row per layout: the old one goes at once (no animation) and the new one slides into its line, so the
            // field grows into empty space and the actions never cross it.
            HStack(spacing: 4) { actionButtons }
                .id(wide)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -10)).animation(.smooth(duration: 0.3).delay(0.1)),
                                        removal: .opacity.animation(nil)))
        }
        .padding(4)
        // The ideal width: the actions line sets it and the wide field stretches to match.
        .fixedSize()
    }

    /// Only on the two-line field, like a search field's: empties it and keeps the cursor in it.
    private var clearButton: some View {
        Button {
            model.stillPointer = NSEvent.mouseLocation
            model.instruction = ""
            if let field = model.field { field.window?.makeFirstResponder(field) }
        } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .padding(.trailing, 6)
        .help("Clear")
        .accessibilityLabel("Clear Instruction")
        // Gone at once when the field folds, so it never floats where the field's end was.
        .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(nil)))
    }

    @ViewBuilder private var actionButtons: some View {
        ForEach(Array(model.actions.enumerated()), id: \.element.id) { index, action in
            let isSelected = model.selected == index
            Button { pick(index) } label: {
                HStack(spacing: 4) {
                    Image(systemName: action.symbol).imageScale(.small)
                    Text(action.title)
                }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .foregroundStyle(isSelected ? .white : .primary)
                    .background(Capsule().fill(isSelected ? Color.accentColor : .clear))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .onHover { inside in
                guard inside, model.instruction.isEmpty, NSEvent.mouseLocation != model.stillPointer else { return }
                model.stillPointer = nil
                model.selected = index
            }
        }
        levelChip
    }

    /// The run's level; Up/Down step it, a click cycles it. Sized for the widest title so the capsule never clips.
    private var levelChip: some View {
        Button { model.level = model.level.next } label: {
            HStack(spacing: 2) {
                ZStack(alignment: .trailing) {
                    ForEach(Level.allCases, id: \.self) { Text($0.title).opacity($0 == model.level ? 1 : 0) }
                }
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Level: ↑/↓ to change")
        .accessibilityLabel("Level")
        .accessibilityValue(model.level.title)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.level = model.level.stepped(by: 1)
            case .decrement: model.level = model.level.stepped(by: -1)
            @unknown default: break
            }
        }
    }

    private func status(_ text: String, hint: String? = nil, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 8) {
            icon().frame(width: 16, height: 16)
            Text(text)
            if let hint { Text(hint).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).foregroundStyle(color).imageScale(.medium)
    }
}

final class KeyPanel: NSPanel {
    /// `--demo`: never key, so a screenshot run doesn't take the keyboard.
    override var canBecomeKey: Bool { !AppWindows.isDemo }
}

@MainActor
final class PopupController {
    static let margin: CGFloat = 12          // transparent room around the glass for its shadow
    private static let gap: CGFloat = 8      // space between the selection and the glass

    private let model = PopupModel()
    private var panel: KeyPanel?
    private var selection: Selection?
    private var work: Task<Void, Never>?
    /// Identifies the run that owns `work`.
    private var runID = 0
    private var hideTask: Task<Void, Never>?
    private var monitors: [Any] = []
    private var anchor: CGRect?
    /// The previewed result and the selection it would replace; nil once replaced, copied or discarded.
    private var pending: (text: String, selection: Selection)?
    /// Discards the preview when another app comes to the front.
    private var activation: NSObjectProtocol?
    /// Refits the panel when a long instruction moves the actions to a second line.
    private var layoutWatch: AnyCancellable?
    /// A selection read is in flight: another ⌥Space waits for it instead of starting a second read.
    private var isReading = false

    /// ⌥Space opens the menu (or closes it); ⌥1…⌥9 pass an action index and run it straight away.
    func trigger(_ action: Int? = nil) {
        // Any Retext shortcut while a preview shows discards it, like Esc.
        if pending != nil { return close() }
        if panel?.isVisible == true, model.phase == .menu {
            // The menu is open: ⌥N runs on the selection already read; a second ⌘C would hit Retext's own field.
            guard let action else { return close() }
            return run(action)
        }
        guard work == nil, !isReading else { return }
        isReading = true
        Task {
            let read = await SelectionIO.read()
            isReading = false
            guard let selection = read else {
                return flash(.message("Select text first", isError: false), near: nil, for: 1.5)
            }
            if Engine.isTooLong(selection.text) {
                // en_US grouping, like the rest of the English UI: "50,000" whatever the Mac's region.
                let limit = Engine.maxSelectionLength.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
                return flash(.message("Selection too long (over \(limit) characters)", isError: true), near: selection.rect, for: 3)
            }
            self.selection = selection
            model.actions = AppState.shared.settings.actions
            if let action, action >= model.actions.count { return }
            // Without animation: a bar left two-line by a long instruction would otherwise play the collapse as it reopens.
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) {
                model.selected = nil
                model.stillPointer = NSEvent.mouseLocation
                model.instruction = ""
                model.level = AppState.shared.settings.defaultLevel
                model.phase = action.map { _ in .working("Working…") } ?? .menu
            }
            show(near: selection.rect)
            if let action { run(action) }
        }
    }

    func demo(_ state: String) {
        model.actions = AppState.shared.settings.actions
        model.level = CommandLine.arguments.last.flatMap(Level.init(rawValue:)) ?? AppState.shared.settings.defaultLevel
        // `--demo menu typing|long|expand|collapse`: an instruction being typed (wider than the field), one long enough for
        // the two-line bar, one that grows past 40 characters 2 s in, or that and then cleared 3.5 s in, to show the switches.
        let typed = state == "menu" ? ["typing": "make it shorter and friendlier but kee", "expand": "make it shorter and friendlier but kee",
                                       "collapse": "make it shorter and friendlier but kee",
                                       "long": "Rewrite this as a short, friendly reply and keep the dates"][CommandLine.arguments.last ?? ""] : nil
        if let typed { model.instruction = typed }
        model.phase = switch state {
        case "working": .working("Translating to Czech…")
        case "done": .done
        case "error": .message(ClaudeFailure.other("").message(for: AppState.shared.settings.provider), isError: true)
        case "empty": .message("Select text first", isError: false)
        case "nochange": .message("No changes needed", isError: false, symbol: "checkmark.circle")
        case "preview": .preview(TextDiff.words(old: Self.demoOriginal(long: CommandLine.arguments.last == "long"),
                                                new: Self.demoResult(long: CommandLine.arguments.last == "long")))
        default: .menu
        }
        let f = (NSScreen.main ?? NSScreen.screens.first)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        show(near: CGRect(x: f.midX - 200, y: f.height / 2 - 20, width: 400, height: 18))
        // Edit the field as while typing (the cursor at the end, scrolled to it); a demo panel is never key, so no caret shows.
        if typed != nil, let field = model.field, panel?.makeFirstResponder(field) == true, let editor = field.currentEditor() as? NSTextView {
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            // After the panel's first layout pass, which would reset the scroll.
            DispatchQueue.main.async { editor.scrollRangeToVisible(editor.selectedRange()) }
            if CommandLine.arguments.last == "collapse" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [model] in model.instruction = "" }
            }
            if ["expand", "collapse"].contains(CommandLine.arguments.last) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { editor.insertText("p the dates please", replacementRange: editor.selectedRange()) }
            }
        }
        if let panel {  // screencapture -R rectangle (top-left origin) for screenshots
            let r = panel.frame
            print("capture \(Int(r.minX)),\(Int(f.maxY - r.maxY)),\(Int(r.width)),\(Int(r.height))")
            print("window \(panel.windowNumber)")  // for screencapture -l
            fflush(stdout)
        }
    }

    private static func demoOriginal(long: Bool) -> String {
        let text = "Hi Anna, thank you for you're message. I will sent the documents tomorow morning, and we can discuss about it on Friday."
        return long ? Array(repeating: text, count: 12).joined(separator: "\n\n") : text
    }

    private static func demoResult(long: Bool) -> String {
        let text = "Hi Anna, thank you for your message. I will send the documents tomorrow morning, and we can discuss it on Friday."
        return long ? Array(repeating: text, count: 12).joined(separator: "\n\n") : text
    }

    // MARK: Flow

    private func run(_ index: Int) {
        guard let selection, work == nil, model.actions.indices.contains(index) else { return }
        let action = model.actions[index]
        let settings = AppState.shared.settings
        model.selected = index
        execute(Engine.job(for: action, level: model.level, settings: settings,
                           bundleID: selection.app.bundleIdentifier),
                progress: progress(for: action))
    }

    private func runInstruction() {
        let instruction = model.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selection, !instruction.isEmpty else { return }
        execute(Engine.job(instruction: instruction, level: model.level, settings: AppState.shared.settings,
                           bundleID: selection.app.bundleIdentifier),
                progress: "Working…")
    }

    private func progress(for action: CustomAction) -> String {
        switch action.kind {
        case .grammar: "Fixing grammar…"
        case .translate: "Translating to \(action.title)…"
        case .other: "\(action.title)…"
        }
    }

    private func execute(_ job: Job, progress: String) {
        guard let selection, work == nil else { return }
        hideTask?.cancel()
        model.phase = .working(model.level == .medium ? progress : "\(progress) · \(model.level.title)")
        fit()
        runID &+= 1
        let id = runID
        let level = model.level, timeout = level.timeout
        work = Task {
            // After Esc and a fast re-trigger, `work` already belongs to the next run.
            defer { if runID == id { work = nil } }
            do {
                let result = try await result(of: job, level: level, timeout: timeout, for: selection)
                // A late ⌘C watch still running could restore the clipboard over a fast copied result.
                await SelectionIO.settle()
                // A cache hit returns without a cancellation check; after Esc nothing may show, copy or paste.
                try Task.checkCancellation()
                if Engine.isUnchanged(input: selection.text, output: result) {
                    return flash(.message("No changes needed", isError: false, symbol: "checkmark.circle"), for: 1.5)
                }
                let final = keepOuterWhitespace(of: selection.text, around: result)
                if !selection.editable { return copy(final, note: "Copied to clipboard") }
                if selection.hasAttachment { return copy(final, note: "Selection has an image, copied instead") }
                if !SelectionIO.stillSelected(selection) { return copy(final, note: "Selection changed. Copied.") }
                if AppState.shared.settings.previewBeforeReplace { return preview(final, for: selection) }
                await replace(selection, with: final)
            } catch {
                guard !Task.isCancelled, model.phase != .menu, panel?.isVisible == true else { return }
                let failure = error as? ClaudeFailure ?? .other("")
                if failure == .notFound || failure == .notLoggedIn { AppState.shared.checkProvider() }
                flash(.message(failure.message(for: job.provider), isError: true), for: failure == .other("") ? 3 : 5)
            }
        }
    }

    private func replace(_ selection: Selection, with text: String) async {
        panel?.orderOut(nil)
        await SelectionIO.replace(in: selection.app, with: text, attributes: selection.attributes)
        flash(.done, near: selection.rect, for: 1.2)
    }

    /// Shows the result with its changes marked and waits: Return replaces, Esc discards, ⌘C copies. No timer closes it.
    /// Shown only while the selection's app is still in front; otherwise the result is copied, so the preview never
    /// takes the keyboard from another app. Switching apps while it shows discards it.
    private func preview(_ text: String, for selection: Selection) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == selection.app.processIdentifier else {
            return copy(text, note: "Selection changed. Copied.")
        }
        hideTask?.cancel()
        pending = (text, selection)
        model.phase = .preview(TextDiff.words(old: selection.text, new: text))
        fit()
        // Key again, in case a click elsewhere took the keyboard while the provider worked.
        panel?.makeKeyAndOrderFront(nil)
        // One observer is enough: it acts only while a preview is pending, and close() removes it.
        if activation == nil { activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.pending != nil { self?.close() } }
        } }
    }

    /// Return in the preview: the same replace as without it, after checking the selection is still there.
    private func confirmPreview() {
        guard let pending, work == nil else { return }
        self.pending = nil
        if !SelectionIO.stillSelected(pending.selection) { return copy(pending.text, note: "Selection changed. Copied.") }
        runID &+= 1
        let id = runID
        work = Task {
            defer { if runID == id { work = nil } }
            // Wait (up to 1 s) for Return to come up while the panel still takes the keys, so a held Return
            // doesn't repeat into the source app after the paste re-activates it.
            var waited = 0
            while Self.returnIsDown, waited < 50 { try? await Task.sleep(for: .milliseconds(20)); waited += 1 }
            guard !Task.isCancelled else { return }
            await replace(pending.selection, with: pending.text)
        }
    }

    private static var returnIsDown: Bool {
        [kVK_Return, kVK_ANSI_KeypadEnter].contains { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    }

    private func copyPreview() {
        guard let pending else { return }
        self.pending = nil
        copy(pending.text, note: "Copied to clipboard")
    }

    /// The cached result when provider, model, effort, prompt and text match an entry in the history; otherwise the answer after
    /// `Engine.checkLayout`, recorded. A rejected answer is never recorded, so it can't come back as a cache hit.
    /// With History off, the last result is still kept in memory (`HistoryRetention.memoryLimit`), never on disk.
    private func result(of job: Job, level: Level, timeout: Duration, for selection: Selection) async throws -> String {
        let state = AppState.shared
        let key = Engine.cacheKey(job, baseURL: state.settings.custom.baseURL, text: selection.text)
        if let hit = state.history.lookup(key) {
            state.usage.recordHit()
            return hit.output
        }
        let clock = ContinuousClock(), start = clock.now
        let output = try await ProviderRunner.run(job, text: selection.text, settings: state.settings, timeout: timeout)
        let duration = start.duration(to: clock.now)
        try Task.checkCancellation()
        state.usage.recordCall(model: job.model, output: output)
        // A truncated answer would replace the selection with part of it.
        try output.checkComplete()
        guard let text = Engine.checkLayout(input: selection.text, output: output.text, kind: job.kind, styled: job.styled) else { throw ClaudeFailure.extraText }
        state.history.add(HistoryEntry(key: key, appName: selection.app.localizedName ?? "", bundleID: selection.app.bundleIdentifier,
                                       title: job.title, kind: job.kind, input: selection.text, output: text, level: level,
                                       provider: job.provider, model: job.model, effort: job.effort,
                                       inputTokens: output.inputTokens, outputTokens: output.outputTokens, costUSD: output.costUSD,
                                       durationSeconds: Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18),
                          retention: state.settings.historyRetention)
        return text
    }

    /// For text that can't be edited in place: copy the result; while the bubble shows, ⌘Z brings the old clipboard back.
    private func copy(_ text: String, note: String) {
        let restore = SelectionIO.copyRestorable(text)
        Hotkeys.undo = nil
        if let restore {
            Hotkeys.undo = { [weak self] in
                restore()
                self?.flash(.message("Clipboard restored", isError: false, symbol: "arrow.uturn.backward"), for: 1.2)
            }
        }
        flash(.message(note, isError: false, hint: restore == nil ? nil : "⌘Z restores previous", symbol: "doc.on.clipboard"), for: 4)
    }

    private func cancel() {
        work?.cancel()
        work = nil
        close()
    }

    private func keepOuterWhitespace(of original: String, around result: String) -> String {
        let leading = original.prefix { $0.isWhitespace || $0.isNewline }
        let trailing = original.reversed().prefix { $0.isWhitespace || $0.isNewline }.reversed()
        return leading + result + String(trailing)
    }

    // MARK: Window

    /// `key: false` for a bubble that only shows an outcome: it must not take the keyboard back from the app just pasted into.
    private func show(near rect: CGRect?, key: Bool = true) {
        hideTask?.cancel()
        let panel = self.panel ?? makePanel()
        // Without a selection rect, the pointer now (in the same top-left coordinates), so a later fit() doesn't follow the mouse.
        let mouse = NSEvent.mouseLocation, top = NSScreen.screens.first?.frame.maxY ?? 0
        anchor = rect ?? CGRect(x: mouse.x, y: top - mouse.y - 16, width: 0, height: 32)
        panel.setFrame(frame(near: anchor, size: fittingSize()), display: true)
        panel.alphaValue = 1
        // `--demo`: shown behind other windows without becoming key, so typing stays with the app in front.
        if AppWindows.isDemo { return panel.orderBack(nil) }
        guard key else { return panel.orderFrontRegardless() }
        panel.makeKeyAndOrderFront(nil)
        if model.phase == .menu, let field = model.field { panel.makeFirstResponder(field) }
        installMonitors()
    }

    /// The SwiftUI content's own size for the current phase.
    private func fittingSize() -> CGSize {
        panel?.contentView?.layoutSubtreeIfNeeded()
        return panel?.contentView?.fittingSize ?? .zero
    }

    /// After a phase change: grow the panel if the new content is wider, so nothing clips. It never shrinks while open,
    /// which keeps the capsule anchored while it animates.
    private func fit() {
        DispatchQueue.main.async { [self] in
            guard let panel, panel.isVisible else { return }
            let needed = fittingSize()
            let size = CGSize(width: max(needed.width, panel.frame.width), height: max(needed.height, panel.frame.height))
            if size != panel.frame.size { panel.setFrame(frame(near: anchor, size: size), display: true) }
        }
    }

    private func flash(_ phase: PopupModel.Phase, near rect: CGRect? = nil, for seconds: Double) {
        model.phase = phase
        // VoiceOver doesn't follow the non-key panel: say the outcome and errors aloud.
        switch phase {
        case .done: AccessibilityNotification.Announcement("Replaced").post()
        case .message(let text, true, _, _): AccessibilityNotification.Announcement(text).post()
        default: break
        }
        if panel?.isVisible != true { show(near: rect, key: false) } else { fit() }
        panel?.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    private func close() {
        pending = nil
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        Hotkeys.undo = nil
        removeMonitors()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }) {
            Task { @MainActor in if panel.alphaValue == 0 { panel.orderOut(nil) } }
        }
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = AppWindows.isDemo ? .normal : .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: PopupView(model: model, pick: { [weak self] in self?.run($0) }, choose: { [weak self] choice in
            switch choice {
            case .replace: self?.confirmPreview()
            case .discard: self?.cancel()
            case .copy: self?.copyPreview()
            }
        }))
        host.sizingOptions = [.intrinsicContentSize]
        layoutWatch = model.$instruction.map { $0.count > PopupModel.wideAfter }.removeDuplicates()
            .sink { [weak self] _ in self?.fit() }
        panel.contentView = host
        self.panel = panel
        return panel
    }

    /// Below the selection, left-aligned with it; above it when there is no room below. Falls back to the mouse pointer.
    private func frame(near rect: CGRect?, size: CGSize) -> CGRect {
        let m = Self.margin, gap = Self.gap
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let anchor: CGRect
        if let rect {
            anchor = CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        } else {
            let mouse = NSEvent.mouseLocation
            anchor = CGRect(x: mouse.x, y: mouse.y - 16, width: 0, height: 32)
        }
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.minX, y: anchor.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(origin: anchor.origin, size: size)
        var y = anchor.minY - gap + m - size.height
        model.above = y < visible.minY
        if model.above { y = anchor.maxY + gap - m }
        let x = min(max(anchor.minX - m, visible.minX), visible.maxX - size.width)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // MARK: Input

    private func installMonitors() {
        removeMonitors()
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            (self?.handle(event) ?? false) ? nil : event
        }) { monitors.append(keys) }
        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            // A click elsewhere closes the menu and discards a preview.
            Task { @MainActor in if self?.model.phase == .menu || self?.pending != nil { self?.close() } }
        }) { monitors.append(clicks) }
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// The field keeps first responder throughout; a highlighted button is model state only, so typing always lands in the field.
    /// Only the bar's own keys: a local monitor also sees keys meant for Settings or Onboarding.
    private func handle(_ event: NSEvent) -> Bool {
        guard event.window === panel else { return false }
        let key = Int(event.keyCode)
        if key == kVK_Escape { cancel(); return true }
        if case .preview = model.phase {
            // After Return, pending is nil but the panel keeps the keys until the replace: swallow repeats.
            guard pending != nil else { return true }
            if key == kVK_Return || key == kVK_ANSI_KeypadEnter { confirmPreview() }
            // The key code works on any layout (Cyrillic); the character keeps ⌘C where C sits elsewhere (Dvorak).
            if event.modifierFlags.contains(.command), key == kVK_ANSI_C || event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyPreview()
            }
            return true
        }
        guard model.phase == .menu, !event.modifierFlags.contains(.command) else { return false }
        let count = model.actions.count
        let isReturn = key == kVK_Return || key == kVK_ANSI_KeypadEnter
        // Up/Down step the level wherever the highlight is; swallowing them keeps the field's cursor still.
        if key == kVK_UpArrow || key == kVK_DownArrow {
            model.level = model.level.stepped(by: key == kVK_UpArrow ? 1 : -1)
            return true
        }
        guard let selected = model.selected else {
            let empty = model.instruction.isEmpty
            switch key {
            case _ where isReturn: runInstruction()
            case kVK_RightArrow where empty && count > 0, kVK_Tab where count > 0: model.selected = 0
            case kVK_LeftArrow where empty && count > 0: model.selected = count - 1
            default: return false
            }
            return true
        }
        switch key {
        case kVK_LeftArrow: model.selected = selected == 0 ? nil : selected - 1
        case kVK_RightArrow, kVK_Tab: model.selected = selected == count - 1 ? nil : selected + 1
        case _ where isReturn, kVK_Space: run(selected)
        default:
            model.selected = nil
            return false
        }
        return true
    }
}
