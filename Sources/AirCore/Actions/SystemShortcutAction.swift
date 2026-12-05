import CoreGraphics
import Foundation

/// Built-in macOS navigation & window-management shortcuts exposed in the floating Shortcut Overlay HUD.
/// Features that exist in code but aren't ready to ship yet.
public enum FeatureFlags {
    /// The Command Bar only logs a dry run so far; hidden from the menu, wheel and ⌃⌥Space until it acts.
    public static let commandBar = false
}

public enum SystemShortcutAction: String, CaseIterable, Identifiable, Sendable, Codable {
    case missionControl
    case appExpose
    case previousSpace
    case nextSpace
    case switchLastApp
    case navigateBack
    case showDesktop
    case dictationFn
    case commandBar

    public var id: String { rawValue }

    /// Short, scannable label displayed beneath each overlay button icon.
    public var title: String {
        switch self {
        case .missionControl: return "Windows"
        case .appExpose: return "App Win"
        case .previousSpace: return "Prev"
        case .nextSpace: return "Next"
        case .switchLastApp: return "Switch"
        case .navigateBack: return "Back"
        case .showDesktop: return "Desktop"
        case .dictationFn: return "Dictate"
        case .commandBar: return "Command"
        }
    }

    /// Compact keyboard shortcut hint shown on hover / subtitle.
    public var shortcutHint: String {
        switch self {
        case .missionControl: return "⌃↑"
        case .appExpose: return "⌃↓"
        case .previousSpace: return "⌃←"
        case .nextSpace: return "⌃→"
        case .switchLastApp: return "⌘⇥"
        case .navigateBack: return "⌘["
        case .showDesktop: return "F11"
        case .dictationFn: return "fn ×2"
        case .commandBar: return "⌃⌥␣"
        }
    }

    /// SF Symbol representing the shortcut cleanly inside the floating HUD.
    public var symbolName: String {
        switch self {
        case .missionControl: return "rectangle.3.group"
        case .appExpose: return "macwindow.on.rectangle"
        case .previousSpace: return "chevron.left.2"
        case .nextSpace: return "chevron.right.2"
        case .switchLastApp: return "arrow.left.arrow.right"
        case .navigateBack: return "chevron.backward"
        case .showDesktop: return "menubar.dock.rectangle"
        case .dictationFn: return "mic.fill"
        case .commandBar: return "sparkles"
        }
    }

    /// Tooltip explaining the action in plain language.
    public var helpText: String {
        switch self {
        case .missionControl: return "Mission Control — show all open windows (like 3-finger swipe up)"
        case .appExpose: return "App Exposé — show all windows of the current app (⌃↓)"
        case .previousSpace: return "Switch to previous desktop Space (⌃←)"
        case .nextSpace: return "Switch to next desktop Space (⌃→)"
        case .switchLastApp: return "Switch to the last used app (⌘Tab)"
        case .navigateBack: return "Navigate back in browsers, Finder, or editors (⌘[)"
        case .showDesktop: return "Reveal the Desktop (F11)"
        case .dictationFn: return "Dictation (fn ×2) — double-taps fn to toggle voice dictation"
        case .commandBar: return "Open AirControl Command Bar (⌃⌥Space)"
        }
    }

    /// Executes the macOS shortcut without stealing focus from the frontmost app.
    @MainActor
    public func perform(onCommandBar: (() -> Void)? = nil) {
        switch self {
        case .missionControl:
            CursorController.openMissionControl()
        case .appExpose:
            // Control + Down Arrow
            CursorController.postKeyCombo(keyCode: 125, flags: .maskControl)
        case .previousSpace:
            // Control + Left Arrow
            CursorController.postKeyCombo(keyCode: 123, flags: .maskControl)
        case .nextSpace:
            // Control + Right Arrow
            CursorController.postKeyCombo(keyCode: 124, flags: .maskControl)
        case .switchLastApp:
            // Command + Tab
            CursorController.postKeyCombo(keyCode: 48, flags: .maskCommand)
        case .navigateBack:
            // Command + [
            CursorController.postKeyCombo(keyCode: 33, flags: .maskCommand)
        case .showDesktop:
            // F11
            CursorController.postKeyCombo(keyCode: 103, flags: [])
        case .dictationFn:
            // Double-tap Fn / Globe key (keyCode 63) for hands-free dictation toggle
            Task {
                await CursorController.simulateFnDoubleTap()
            }
        case .commandBar:
            onCommandBar?()
        }
    }
}
