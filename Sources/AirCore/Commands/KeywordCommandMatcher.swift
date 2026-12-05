import Foundation

/// Tier 0 instant, zero-latency deterministic matcher for simple commands.
public enum KeywordCommandMatcher {
    public static func match(_ rawText: String) -> PlannedCommand? {
        let trimmed = rawText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        switch normalized {
        case "click":
            return PlannedCommand(action: "click", summary: "Click at cursor")
        case "double click", "double-click":
            return PlannedCommand(action: "double_click", summary: "Double-click at cursor")
        case "right click", "right-click":
            return PlannedCommand(action: "right_click", summary: "Right-click at cursor")
        case "scroll down":
            return PlannedCommand(action: "scroll", direction: "down", summary: "Scroll down")
        case "scroll up":
            return PlannedCommand(action: "scroll", direction: "up", summary: "Scroll up")
        case "next app", "switch app":
            return PlannedCommand(action: "press_keys", target: "cmd+tab", summary: "Switch to next app")
        case "previous app":
            return PlannedCommand(action: "press_keys", target: "cmd+shift+tab", summary: "Switch to previous app")
        case "mission control":
            return PlannedCommand(action: "mission_control", summary: "Open Mission Control")
        case "undo":
            return PlannedCommand(action: "press_keys", target: "cmd+z", summary: "Undo last action")
        case "copy":
            return PlannedCommand(action: "press_keys", target: "cmd+c", summary: "Copy selection")
        case "paste":
            return PlannedCommand(action: "press_keys", target: "cmd+v", summary: "Paste from clipboard")
        default:
            break
        }

        if normalized.hasPrefix("open ") {
            let origWords = trimmed.split(whereSeparator: \.isWhitespace)
            let appWords = Array(origWords.dropFirst())
            guard (1...3).contains(appWords.count) else { return nil }
            let lowerApp = appWords.map { $0.lowercased() }.joined(separator: " ")
            if lowerApp == "mission control" {
                return PlannedCommand(action: "mission_control", summary: "Open Mission Control")
            }
            let formattedApp = appWords.map { word -> String in
                let str = String(word)
                let hasUpper = str.contains(where: \.isUppercase)
                return hasUpper ? str : str.capitalized
            }.joined(separator: " ")

            return PlannedCommand(
                action: "open_app",
                target: formattedApp,
                summary: "Open \(formattedApp)"
            )
        }

        return nil
    }
}
