import AppKit
import Combine
import Foundation
import SwiftUI

/// Floating non-activating panel so dictation apps can insert text without stealing focus from
/// the target app behind the cursor (or optionally activating AirControl as a fallback).
@MainActor
public final class NonActivatingPanel: NSPanel {
    public var onCancel: (() -> Void)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Manages the Command Bar panel lifecycle, pre-open context snapshot, 0.8s input debounce,
/// and Spike 3 dry-run preview/logging.
@MainActor
public final class CommandBarController: ObservableObject {
    @Published public var isVisible = false
    @Published public var text = ""
    @Published public var context: ScreenContext?
    @Published public var previewResult: CommandPlanResult?
    @Published public var previewError: String?
    @Published public var isPlanning = false
    @Published public var hintText = "Hold fn to speak · or type a command"
    @Published public var activateAppOnOpen = false
    @Published public var eventLog: [String] = []

    private var panel: NonActivatingPanel?
    private weak var textFieldRef: NSTextField?
    private var debounceTask: Task<Void, Never>?
    private var outsideClickGlobalMonitor: Any?
    private var outsideClickLocalMonitor: Any?
    private let planner = OnDeviceCommandPlanner()

    public init() {}

    public func toggleNearCursor(hint: String? = nil) {
        if isVisible {
            close(reason: "Toggled off")
        } else {
            openNearCursor(hint: hint)
        }
    }

    /// - Parameter cursorOverride: Where the pointer is *meant* to be, when a synthetic move to it
    ///   may not have landed yet (e.g. right after the radial wheel returns the pointer).
    public func openNearCursor(hint: String? = nil, at cursorOverride: CGPoint? = nil) {
        if let hint {
            hintText = hint
        }

        // Capture pointer/window context BEFORE showing our panel.
        let cgCursor = cursorOverride ?? CursorController.currentMouseLocationCG()
        let captured = AccessibilityContextReader.capture(at: cgCursor)

        debounceTask?.cancel()
        text = ""
        context = captured
        previewResult = nil
        previewError = nil
        isPlanning = false
        isVisible = true

        let panel = ensurePanel()
        position(panel: panel, nearCGCursor: cgCursor)

        if activateAppOnOpen {
            NSApp.activate(ignoringOtherApps: true)
        }

        panel.orderFrontRegardless()
        panel.makeKey()

        if let tf = textFieldRef {
            panel.makeFirstResponder(tf)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.installDismissMonitors()
        }

        let modeLabel = activateAppOnOpen ? "activating" : "non-activating"
        appendLog("Opened (\(modeLabel)) targeting \(captured.targetChipLabel)")
    }

    public func close(reason: String = "Closed") {
        debounceTask?.cancel()
        debounceTask = nil
        removeDismissMonitors()
        isVisible = false
        isPlanning = false
        panel?.orderOut(nil)
        appendLog(reason)
    }

    public func handleTextChanged(_ newValue: String) {
        text = newValue
        previewError = nil
        debounceTask?.cancel()

        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            previewResult = nil
            isPlanning = false
            return
        }

        // Fast synchronous check for Tier 0 preview while user finishes speaking/typing.
        if let instant = KeywordCommandMatcher.match(trimmed) {
            previewResult = CommandPlanResult(command: instant, source: .keyword, latencyMs: 0.1)
        }

        let currentContext = context ?? AccessibilityContextReader.capture(at: CursorController.currentMouseLocationCG())
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            await self.planPreview(for: trimmed, context: currentContext)
        }
    }

    public func confirmCurrentCommand() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            close(reason: "Closed empty Command Bar")
            return
        }

        if let preview = previewResult {
            let cmd = preview.command
            appendLog(
                "Confirmed [\(preview.source.rawValue), \(String(format: "%.0f", preview.latencyMs))ms]: \(cmd.action)"
                    + (cmd.target.isEmpty ? "" : " target=\(cmd.target)")
                    + (cmd.direction.isEmpty ? "" : " dir=\(cmd.direction)")
                    + " | input=\"\(trimmed)\""
            )
            close(reason: "Dry-run complete")
        } else {
            let currentContext = context ?? AccessibilityContextReader.capture(at: CursorController.currentMouseLocationCG())
            Task { [weak self] in
                guard let self else { return }
                await self.planPreview(for: trimmed, context: currentContext)
                if let preview = self.previewResult {
                    self.appendLog("Confirmed [\(preview.source.rawValue)]: \(preview.command.action) | input=\"\(trimmed)\"")
                    self.close(reason: "Dry-run complete")
                }
            }
        }
    }

    private func planPreview(for utterance: String, context: ScreenContext) async {
        isPlanning = true
        defer { isPlanning = false }
        do {
            let result = try await planner.route(utterance: utterance, context: context)
            previewResult = result
            previewError = nil
            appendLog("Planned [\(result.source.rawValue), \(String(format: "%.0f", result.latencyMs))ms]: \(result.command.summary)")
        } catch {
            previewError = error.localizedDescription
            appendLog("Planner error: \(error.localizedDescription)")
        }
    }

    private func ensurePanel() -> NonActivatingPanel {
        if let existing = panel {
            return existing
        }

        let panelSize = NSSize(width: 520, height: 148)
        let newPanel = NonActivatingPanel(contentRect: NSRect(origin: .zero, size: panelSize))
        newPanel.onCancel = { [weak self] in
            self?.close(reason: "Cancelled via Esc")
        }
        let rootView = CommandBarView(
            controller: self,
            onTextFieldReady: { [weak self] tf in
                self?.textFieldRef = tf
                if self?.isVisible == true {
                    self?.panel?.makeFirstResponder(tf)
                }
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: panelSize)
        newPanel.contentView = hostingView
        self.panel = newPanel
        return newPanel
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        outsideClickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                if self.panel?.frame.contains(NSEvent.mouseLocation) == false {
                    self.close(reason: "Dismissed by clicking outside")
                }
            }
        }

        outsideClickLocalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let clickedWindowNumber = event.window?.windowNumber
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                if clickedWindowNumber != self.panel?.windowNumber {
                    self.close(reason: "Dismissed by clicking outside")
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let global = outsideClickGlobalMonitor {
            NSEvent.removeMonitor(global)
            outsideClickGlobalMonitor = nil
        }
        if let local = outsideClickLocalMonitor {
            NSEvent.removeMonitor(local)
            outsideClickLocalMonitor = nil
        }
    }

    private func position(panel: NSPanel, nearCGCursor cgCursor: CGPoint) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CursorMapper.mainDisplayBounds().height
        let appKitCursor = CGPoint(x: cgCursor.x, y: primaryHeight - cgCursor.y)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(appKitCursor) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let size = panel.frame.size
        var originX = appKitCursor.x - size.width * 0.5
        var originY = appKitCursor.y - size.height - 24

        // If cursor is near bottom edge, place bar above cursor instead.
        if originY < visibleFrame.minY + 12 {
            originY = appKitCursor.y + 24
        }

        originX = min(max(originX, visibleFrame.minX + 12), visibleFrame.maxX - size.width - 12)
        originY = min(max(originY, visibleFrame.minY + 12), visibleFrame.maxY - size.height - 12)

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func appendLog(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let stamp = formatter.string(from: Date())
        eventLog.insert("[\(stamp)] \(line)", at: 0)
        if eventLog.count > 40 {
            eventLog.removeLast(eventLog.count - 40)
        }
    }
}

private struct CommandBarView: View {
    @ObservedObject var controller: CommandBarController
    let onTextFieldReady: (NSTextField) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("🎯 \(controller.context?.targetChipLabel ?? "Desktop")")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.22), in: Capsule())
                    .lineLimit(1)

                CommandTextField(
                    text: Binding(
                        get: { controller.text },
                        set: { controller.handleTextChanged($0) }
                    ),
                    placeholder: "Say or type a command…",
                    onSubmit: { controller.confirmCurrentCommand() },
                    onEscape: { controller.close(reason: "Cancelled via Esc") },
                    onReady: onTextFieldReady
                )
                .frame(height: 24)

                Button {
                    controller.close(reason: "Closed via button")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close (Esc)")
            }

            if controller.isPlanning {
                Text("Thinking on-device…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let preview = controller.previewResult {
                HStack(spacing: 6) {
                    Text("→ \(preview.command.summary.isEmpty ? preview.command.action : preview.command.summary)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(preview.command.requiresConfirmation ? .orange : .green)
                        .lineLimit(1)
                    Spacer()
                    Text("\(preview.source.rawValue) · \(String(format: "%.0f", preview.latencyMs))ms")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text("Return to log dry-run · Esc to cancel")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let error = controller.previewError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else {
                Text("🎙 \(controller.hintText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 520)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }
}

private struct CommandTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    let onEscape: () -> Void
    let onReady: (NSTextField) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = placeholder
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.delegate = context.coordinator
        DispatchQueue.main.async {
            onReady(field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let parent: CommandTextField

        init(_ parent: CommandTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }
    }
}
