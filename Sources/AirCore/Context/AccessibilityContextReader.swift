import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Frame and label of a clickable UI control currently under or snapped near the cursor.
public struct TargetElementHighlight: Sendable, Equatable {
    public let frame: CGRect
    public let role: String
    public let label: String

    public init(frame: CGRect, role: String, label: String) {
        self.frame = frame
        self.role = role
        self.label = label
    }

    public var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }
}

/// Snapshot of the active app, window, and UI element under the cursor before a command runs.
public struct ScreenContext: Sendable, Codable, Equatable {
    public let frontAppName: String
    public let frontAppBundleID: String
    public let windowUnderCursorTitle: String
    public let windowUnderCursorApp: String
    public let elementRole: String
    public let elementTitle: String
    public let elementDescription: String
    public let cursorX: Int
    public let cursorY: Int
    public let visibleButtons: [String]

    public init(
        frontAppName: String,
        frontAppBundleID: String,
        windowUnderCursorTitle: String,
        windowUnderCursorApp: String,
        elementRole: String,
        elementTitle: String,
        elementDescription: String,
        cursorX: Int,
        cursorY: Int,
        visibleButtons: [String]
    ) {
        self.frontAppName = frontAppName
        self.frontAppBundleID = frontAppBundleID
        self.windowUnderCursorTitle = windowUnderCursorTitle
        self.windowUnderCursorApp = windowUnderCursorApp
        self.elementRole = elementRole
        self.elementTitle = elementTitle
        self.elementDescription = elementDescription
        self.cursorX = cursorX
        self.cursorY = cursorY
        self.visibleButtons = visibleButtons
    }

    public var targetChipLabel: String {
        let app = windowUnderCursorApp.isEmpty ? frontAppName : windowUnderCursorApp
        let win = windowUnderCursorTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !app.isEmpty && !win.isEmpty {
            return "\(app) — \(win)"
        }
        if !app.isEmpty {
            return app
        }
        return "Desktop"
    }

    public var promptSummary: String {
        var lines: [String] = [
            "Front app: \(frontAppName.isEmpty ? "Unknown" : frontAppName) (\(frontAppBundleID))",
            "Cursor: (\(cursorX), \(cursorY))",
        ]
        if !windowUnderCursorApp.isEmpty || !windowUnderCursorTitle.isEmpty {
            lines.append("Window under cursor: \(windowUnderCursorApp) — \(windowUnderCursorTitle)")
        }
        if !elementRole.isEmpty || !elementTitle.isEmpty || !elementDescription.isEmpty {
            lines.append("Element under cursor: role=\(elementRole), title=\(elementTitle), description=\(elementDescription)")
        }
        if !visibleButtons.isEmpty {
            lines.append("Visible buttons/menus: \(visibleButtons.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}

/// Reads structured UI context around the pointer using macOS Accessibility APIs.
public enum AccessibilityContextReader {
    /// System-wide AX element with a short messaging timeout. Setting the timeout on the system-wide
    /// element applies it to every AX call in this process, so a hung or slow app can stall us for at
    /// most ~0.3 s instead of macOS's default ~6 s per request.
    static func boundedSystemWideElement() -> AXUIElement {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.3)
        return element
    }

    public static func capture(at point: CGPoint) -> ScreenContext {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontAppName = frontApp?.localizedName ?? ""
        let frontAppBundleID = frontApp?.bundleIdentifier ?? ""

        guard AXIsProcessTrusted() else {
            return ScreenContext(
                frontAppName: frontAppName,
                frontAppBundleID: frontAppBundleID,
                windowUnderCursorTitle: "",
                windowUnderCursorApp: frontAppName,
                elementRole: "",
                elementTitle: "",
                elementDescription: "",
                cursorX: Int(point.x.rounded()),
                cursorY: Int(point.y.rounded()),
                visibleButtons: []
            )
        }

        let systemWide = boundedSystemWideElement()
        var elementRef: AXUIElement?
        let hitResult = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &elementRef)

        var elementRole = ""
        var elementTitle = ""
        var elementDescription = ""
        var windowTitle = ""
        var windowApp = frontAppName

        if hitResult == .success, let element = elementRef {
            elementRole = stringAttribute("AXRole", of: element)
            elementTitle = bestLabel(of: element)
            elementDescription = stringAttribute("AXDescription", of: element)

            if let windowElement = elementAttribute("AXWindow", of: element) ?? ancestorWindow(of: element) {
                windowTitle = stringAttribute("AXTitle", of: windowElement)
            }

            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success,
               let owner = NSRunningApplication(processIdentifier: pid)?.localizedName {
                windowApp = owner
            }
        }

        var visibleButtons: [String] = []
        if let frontPID = frontApp?.processIdentifier {
            let appElement = AXUIElementCreateApplication(frontPID)
            if let focusedWindow = elementAttribute("AXFocusedWindow", of: appElement) {
                if windowTitle.isEmpty {
                    windowTitle = stringAttribute("AXTitle", of: focusedWindow)
                }
                visibleButtons = collectButtonTitles(in: focusedWindow, maxDepth: 5, maxNodes: 150, maxButtons: 20)
            }
        }

        return ScreenContext(
            frontAppName: frontAppName,
            frontAppBundleID: frontAppBundleID,
            windowUnderCursorTitle: windowTitle,
            windowUnderCursorApp: windowApp,
            elementRole: elementRole,
            elementTitle: elementTitle,
            elementDescription: elementDescription,
            cursorX: Int(point.x.rounded()),
            cursorY: Int(point.y.rounded()),
            visibleButtons: visibleButtons
        )
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let str = value as? String else {
            return ""
        }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func elementAttribute(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let ref = value,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &value) == .success,
              let array = value as? [AXUIElement] else {
            return []
        }
        return array
    }

    private static func ancestorWindow(of element: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<12 {
            guard let node = current else { return nil }
            if stringAttribute("AXRole", of: node) == "AXWindow" {
                return node
            }
            current = elementAttribute("AXParent", of: node)
        }
        return nil
    }

    private static func bestLabel(of element: AXUIElement) -> String {
        // Never read the contents of password fields.
        let isSecure = stringAttribute("AXSubrole", of: element) == "AXSecureTextField"
            || stringAttribute("AXRole", of: element) == "AXSecureTextField"
        for attr in isSecure ? ["AXTitle", "AXLabel"] : ["AXTitle", "AXLabel", "AXValue"] {
            let text = stringAttribute(attr, of: element)
            if !text.isEmpty && text.count <= 80 {
                return text
            }
        }
        return ""
    }

    private static func collectButtonTitles(
        in root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int,
        maxButtons: Int
    ) -> [String] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        var results: [String] = []
        var seenTitles = Set<String>()
        let interactiveRoles: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton"]

        var index = 0
        while index < queue.count, visited < maxNodes, results.count < maxButtons {
            let (node, depth) = queue[index]
            index += 1
            visited += 1

            let role = stringAttribute("AXRole", of: node)
            if interactiveRoles.contains(role) {
                let label = bestLabel(of: node)
                let fallback = label.isEmpty ? stringAttribute("AXDescription", of: node) : label
                if !fallback.isEmpty && !seenTitles.contains(fallback) {
                    seenTitles.insert(fallback)
                    results.append(fallback)
                }
            }

            if depth < maxDepth {
                for child in children(of: node) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return results
    }

    private static func supportsInteractiveAction(_ element: AXUIElement) -> Bool {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(element, &namesRef) == .success,
              let names = namesRef as? [String] else {
            return false
        }
        return names.contains("AXPress") || names.contains("AXConfirm") || names.contains("AXShowMenu")
    }

    private static let clickableRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXTab", "AXTextField", "AXSearchField", "AXComboBox",
        "AXSlider", "AXDisclosureTriangle", "AXIncrementor",
        "AXCell", "AXRow", "AXStaticText",
    ]

    private static let primaryInteractiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXTab", "AXTextField", "AXSearchField", "AXComboBox",
        "AXSlider", "AXDisclosureTriangle", "AXIncrementor",
    ]

    private static func makeHighlight(from element: AXUIElement, role: String) -> TargetElementHighlight? {
        guard let rect = frame(of: element),
              rect.width >= 10, rect.height >= 10,
              rect.width <= 620, rect.height <= 140 else {
            return nil
        }

        var label = bestLabel(of: element)
        if label.isEmpty {
            label = stringAttribute("AXDescription", of: element)
        }
        if label.isEmpty {
            label = stringAttribute("AXHelp", of: element)
        }
        if label.count > 36 {
            label = String(label.prefix(35)) + "…"
        }

        return TargetElementHighlight(frame: rect, role: role, label: label)
    }

    /// Returns the bounding frame and label of a clickable control directly under `point`
    /// (in CoreGraphics top-left coordinates), or `nil` if the cursor is over empty space
    /// or a large container. Detects standard macOS controls as well as web/Electron/SwiftUI
    /// elements exposing `AXPress` up to 6 parent levels up.
    public static func clickableElement(at point: CGPoint) -> TargetElementHighlight? {
        guard AXIsProcessTrusted() else { return nil }
        // Same-process AXUIElementCopyElementAtPosition synchronously invokes AppKit/SwiftUI's
        // MainActor-isolated `accessibilityHitTest(_:)` on the calling thread; never call it off-main
        // when the topmost on-screen window at `point` belongs to this process.
        if !Thread.isMainThread && isPointOverCurrentProcessWindow(point) {
            return nil
        }

        let systemWide = boundedSystemWideElement()
        var elementRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &elementRef) == .success,
              let hit = elementRef else {
            return nil
        }

        var chosen: AXUIElement = hit
        var chosenRole = stringAttribute("AXRole", of: hit)
        var chosenIsPressable = primaryInteractiveRoles.contains(chosenRole) || supportsInteractiveAction(hit)

        // Walk up to 6 ancestors if hit is static text, image, SVG, or generic web/Electron group inside a button/link.
        if !primaryInteractiveRoles.contains(chosenRole) {
            var current: AXUIElement? = hit
            for _ in 0..<6 {
                guard let parent = current.flatMap({ elementAttribute("AXParent", of: $0) }) else { break }
                let parentRole = stringAttribute("AXRole", of: parent)
                if parentRole == "AXWindow" || parentRole == "AXApplication" || parentRole == "AXScrollArea" {
                    break
                }
                let parentPrimary = primaryInteractiveRoles.contains(parentRole)
                let parentPressable = parentPrimary || supportsInteractiveAction(parent)
                if parentPressable, let rect = frame(of: parent),
                   rect.width >= 10, rect.height >= 10,
                   rect.width <= 620, rect.height <= 140 {
                    chosen = parent
                    chosenRole = parentPrimary ? parentRole : "AXButton"
                    chosenIsPressable = true
                    break
                }
                current = parent
            }
        }

        guard chosenIsPressable || clickableRoles.contains(chosenRole) else {
            return nil
        }
        return makeHighlight(from: chosen, role: chosenRole)
    }

    /// Scans clickable UI controls in the window under `point` (bounded BFS) so Aim Assist can perform
    /// instant sub-millisecond spatial lookups in memory without missing tiny icons between ring spokes.
    public static func clickableElementsInWindow(
        at point: CGPoint,
        maxDepth: Int = 7,
        maxNodes: Int = 220,
        maxTargets: Int = 90
    ) -> [TargetElementHighlight] {
        guard AXIsProcessTrusted() else { return [] }
        if !Thread.isMainThread && isPointOverCurrentProcessWindow(point) {
            return []
        }

        let systemWide = boundedSystemWideElement()
        var rootWindow: AXUIElement?
        var hitRef: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hitRef) == .success,
           let hit = hitRef {
            rootWindow = elementAttribute("AXWindow", of: hit) ?? ancestorWindow(of: hit)
        }
        if rootWindow == nil, let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            if Thread.isMainThread || frontPID != ProcessInfo.processInfo.processIdentifier {
                let appEl = AXUIElementCreateApplication(frontPID)
                rootWindow = elementAttribute("AXFocusedWindow", of: appEl)
            }
        }
        guard let window = rootWindow else { return [] }

        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var idx = 0
        var visited = 0
        var results: [TargetElementHighlight] = []
        results.reserveCapacity(min(maxTargets, 64))

        while idx < queue.count, visited < maxNodes, results.count < maxTargets {
            let (node, depth) = queue[idx]
            idx += 1
            visited += 1

            let role = stringAttribute("AXRole", of: node)
            let isPrimary = primaryInteractiveRoles.contains(role)
            let isActionable = isPrimary || (role == "AXGroup" && supportsInteractiveAction(node))

            if isActionable, let highlight = makeHighlight(from: node, role: isPrimary ? role : "AXButton") {
                results.append(highlight)
                // Don't descend into leaf controls like buttons/checkboxes/tabs to save BFS budget.
                if role == "AXButton" || role == "AXCheckBox" || role == "AXRadioButton" || role == "AXTab" {
                    continue
                }
            }

            if depth < maxDepth {
                for child in children(of: node) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return results
    }

    /// Ultra-fast in-memory spatial query selecting the most specific target containing `point`
    /// (smallest area wins for nested controls), or the closest target within `searchRadius` pixels.
    public static func nearestTarget(
        to point: CGPoint,
        in targets: [TargetElementHighlight],
        searchRadius: CGFloat = 44
    ) -> TargetElementHighlight? {
        guard !targets.isEmpty else { return nil }

        var bestContaining: TargetElementHighlight?
        var bestContainingArea = CGFloat.greatestFiniteMagnitude
        var bestNearby: TargetElementHighlight?
        var bestEdgeDist = CGFloat.greatestFiniteMagnitude

        for candidate in targets {
            if candidate.frame.contains(point) {
                let area = candidate.frame.width * candidate.frame.height
                if area < bestContainingArea {
                    bestContainingArea = area
                    bestContaining = candidate
                }
                continue
            }

            guard bestContaining == nil else { continue }
            let clampedX = min(max(point.x, candidate.frame.minX), candidate.frame.maxX)
            let clampedY = min(max(point.y, candidate.frame.minY), candidate.frame.maxY)
            let edgeDist = hypot(point.x - clampedX, point.y - clampedY)
            if edgeDist <= searchRadius, edgeDist < bestEdgeDist {
                bestEdgeDist = edgeDist
                bestNearby = candidate
            }
        }

        return bestContaining ?? bestNearby
    }

    /// Bubble-Cursor target acquisition: checks directly under `point` first, then probes a single compact
    /// 8-direction ring at `searchRadius` pixels to find the closest clickable control without excessive IPC.
    public static func nearestClickableElement(
        to point: CGPoint,
        searchRadius: CGFloat = 30
    ) -> TargetElementHighlight? {
        if let direct = clickableElement(at: point) {
            return direct
        }
        guard searchRadius > 0, AXIsProcessTrusted() else { return nil }

        let directions: [(CGFloat, CGFloat)] = [
            (1, 0), (-1, 0), (0, 1), (0, -1),
            (0.707, 0.707), (-0.707, 0.707), (0.707, -0.707), (-0.707, -0.707),
        ]

        var best: TargetElementHighlight?
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for (dx, dy) in directions {
            let probe = CGPoint(x: point.x + dx * searchRadius, y: point.y + dy * searchRadius)
            guard let candidate = clickableElement(at: probe) else { continue }
            let clampedX = min(max(point.x, candidate.frame.minX), candidate.frame.maxX)
            let clampedY = min(max(point.y, candidate.frame.minY), candidate.frame.maxY)
            let edgeDist = hypot(point.x - clampedX, point.y - clampedY)
            if edgeDist <= searchRadius + 2, edgeDist < bestDistance {
                bestDistance = edgeDist
                best = candidate
            }
        }

        return best
    }

    private static let overlayWindowNumbers = OSAllocatedUnfairLock<Set<Int>>(initialState: [])

    /// Registers a click-through overlay panel's `windowNumber` so `isPointOverCurrentProcessWindow`
    /// ignores transparent AirControl overlays while still guarding every real interactive AirControl window.
    public static func registerClickThroughOverlay(windowNumber: Int) {
        guard windowNumber > 0 else { return }
        overlayWindowNumbers.withLock { _ = $0.insert(windowNumber) }
    }

    /// Thread-safe CoreGraphics check returning true if the topmost non-overlay window at `point`
    /// belongs to the current process (so background AX probes never re-enter SwiftUI off `@MainActor`).
    public static func isPointOverCurrentProcessWindow(_ point: CGPoint) -> Bool {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let ignoredOverlays = overlayWindowNumbers.withLock { $0 }
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return true
        }

        for info in infoList {
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let winNum = info[kCGWindowNumber as String] as? Int, ignoredOverlays.contains(winNum) {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else {
                continue
            }
            let pid = (info[kCGWindowOwnerPID as String] as? pid_t)
                ?? (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init)
                ?? -1
            return pid == myPID
        }
        return false
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, "AXPosition" as CFString, &posRef) == .success,
            AXUIElementCopyAttributeValue(element, "AXSize" as CFString, &sizeRef) == .success,
            let pRef = posRef, CFGetTypeID(pRef) == AXValueGetTypeID(),
            let sRef = sizeRef, CFGetTypeID(sRef) == AXValueGetTypeID()
        else {
            return nil
        }

        let posVal = unsafeDowncast(pRef, to: AXValue.self)
        let sizeVal = unsafeDowncast(sRef, to: AXValue.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &origin),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
