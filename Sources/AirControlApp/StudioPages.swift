import AirCore
import AppKit
import SwiftUI

/// Main window tabs. The Lab holds developer tools and only appears with diagnostics on.
enum StudioTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case guide = "Guide"
    case settings = "Settings"
    case lab = "Lab"
    var id: String { rawValue }

    static var visibleTabs: [StudioTab] {
        Diagnostics.isEnabled ? allCases : [.home, .guide, .settings]
    }
}

// MARK: - Shared styling

extension View {
    /// Quiet rounded panel used across the window.
    func airCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(AirDesign.hairline, lineWidth: 1)
            )
    }
}

private struct PrimaryCapsuleButtonStyle: ButtonStyle {
    var prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, prominent: prominent)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(
                prominent ? AnyShapeStyle(AirDesign.signal) : AnyShapeStyle(Color.primary.opacity(0.09)),
                in: Capsule()
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Capsule())
        }
    }
}

// MARK: - Home

struct HomePage: View {
    @ObservedObject var runtime: SpikeRuntime

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            handStage
            statusCard
            calibrationCard
            quickGestures
        }
    }

    private var handStage: some View {
        ZStack(alignment: .bottomTrailing) {
            TelemetryReader(telemetry: runtime.telemetry) { telemetry in
                HandSkeletonPreviewView(
                    frame: telemetry.latestHandFrame,
                    pinchThreshold: runtime.pinchCloseThreshold,
                    indexDipThreshold: telemetry.liveEffectiveDipThreshold,
                    showActiveZone: runtime.movementMode == .mouseHand && !runtime.calibrationPhase.isActive,
                    zoneLabel: runtime.reachProfile == .compact ? "WRIST PAD" : "AIR PAD",
                    highlightMouseHand: runtime.movementMode == .mouseHand,
                    mouseHandStyle: runtime.mouseHandControlStyle,
                    highlightPenTip: runtime.movementMode == .penPinch,
                    highlightIndexPointer: runtime.movementMode == .indexPoint,
                    activeZone: runtime.reachProfile == .compact
                        ? ActiveZone(minX: 0.37, maxX: 0.63, minY: 0.35, maxY: 0.65)
                        : runtime.comfortPadBounds,
                    statusBadge: runtime.calibrationPhase.isActive
                        ? "Tuning"
                        : (runtime.isHandLocked ? "Locked" : nil),
                    scrollOrigin: telemetry.activeScrollOrigin
                )
            }
            .frame(height: 210)

            if runtime.isTracking {
                TelemetryReader(telemetry: runtime.telemetry) { telemetry in
                    if telemetry.lastActionText != "—" {
                        Text(telemetry.lastActionText)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(10)
                    }
                }
            }
        }
    }

    // MARK: Status

    private enum Status {
        case off, tuning, cameraOnly, locked, active
    }

    private var status: Status {
        if runtime.calibrationPhase.isActive { return .tuning }
        if !runtime.isTracking { return .off }
        if !runtime.driveCursor { return .cameraOnly }
        return runtime.isHandLocked ? .locked : .active
    }

    private var statusCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: statusSymbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(status == .active ? AirDesign.confirm : (status == .off ? Color.secondary : AirDesign.signal))
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                statusSubtitle
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            statusButtons
        }
        .airCard()
    }

    private var statusSymbol: String {
        switch status {
        case .off: return "hand.raised.slash"
        case .tuning: return "slider.horizontal.3"
        case .cameraOnly: return "camera"
        case .locked: return "lock.fill"
        case .active: return "hand.raised.fill"
        }
    }

    private var statusTitle: String {
        switch status {
        case .off: return "AirControl is off"
        case .tuning: return "Tuning to your hand"
        case .cameraOnly: return "The camera is on"
        case .locked: return "Hand control is locked"
        case .active: return "Hand control is on"
        }
    }

    @ViewBuilder
    private var statusSubtitle: some View {
        switch status {
        case .off:
            Text("Press Start, then raise your hand so the camera can see it.")
        case .tuning:
            Text("The pointer is paused until tuning finishes.")
        case .cameraOnly:
            if runtime.accessibilityTrusted {
                Text("Press Start to let your hand move the pointer.")
            } else {
                Text("Allow Accessibility above so AirControl can move the pointer.")
            }
        case .locked:
            Text("Your hand is ignored. Hold a fist for about a second to unlock.")
        case .active:
            if runtime.isLowLight {
                Text("It's a bit dark. More light makes gestures more reliable.")
            } else {
                Text("Make a fist to pause. Press ⌃⌥Esc to stop at any time.")
            }
        }
    }

    @ViewBuilder
    private var statusButtons: some View {
        switch status {
        case .off:
            Button {
                runtime.togglePower()
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(PrimaryCapsuleButtonStyle(prominent: true))
        case .tuning:
            EmptyView()
        case .cameraOnly:
            HStack(spacing: 8) {
                Button("Turn Off") { runtime.setTracking(false) }
                    .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
                Button {
                    runtime.togglePower()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .buttonStyle(PrimaryCapsuleButtonStyle(prominent: true))
                .disabled(!runtime.accessibilityTrusted)
            }
        case .locked:
            HStack(spacing: 8) {
                Button("Unlock") { runtime.setHandLocked(false) }
                    .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
                Button {
                    runtime.togglePower()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
            }
        case .active:
            Button {
                runtime.togglePower()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
        }
    }

    // MARK: Calibration

    @ViewBuilder
    private var calibrationCard: some View {
        let phase = runtime.calibrationPhase
        if phase.isActive {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Step \(phase.stepNumber ?? 1) of 3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AirDesign.signal)
                    Spacer()
                    Button("Cancel") { runtime.cancelCalibration() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12))
                }
                Text(phase.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(phase.instruction)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .indexDips(let done, let dipping) = phase {
                    HStack(spacing: 8) {
                        ForEach(0..<CalibrationPhase.requiredDips, id: \.self) { i in
                            Circle()
                                .fill(i < done ? AirDesign.confirm : (i == done && dipping ? AirDesign.signal : Color.primary.opacity(0.12)))
                                .frame(width: 12, height: 12)
                        }
                    }
                }
                ProgressView(value: phase.progress)
                    .tint(AirDesign.signal)
            }
            .airCard()
        } else if case .failed(let message) = phase {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(AirDesign.signal)
                Text(message)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Not Now") { runtime.dismissCalibrationResult() }
                    .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
                Button("Try Again") { runtime.startCalibration() }
                    .buttonStyle(PrimaryCapsuleButtonStyle(prominent: true))
            }
            .airCard()
        } else if case .completed = phase {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(AirDesign.confirm)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tuned to your hand")
                        .font(.system(size: 13, weight: .semibold))
                    Text(phase.instruction)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { runtime.dismissCalibrationResult() }
                    .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
            }
            .airCard()
        } else {
            HStack(spacing: 12) {
                Image(systemName: "hand.point.up.left")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(runtime.savedCalibration == nil ? "Tune to your hand" : "Tuned to your hand")
                        .font(.system(size: 13, weight: .semibold))
                    Text(runtime.savedCalibration?.summaryText
                         ?? "About 10 seconds. Makes clicks and pinches match the way your hand moves.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(runtime.savedCalibration == nil ? "Start Tuning" : "Tune Again") {
                    runtime.startCalibration()
                }
                .buttonStyle(PrimaryCapsuleButtonStyle(prominent: false))
            }
            .airCard()
        }
    }

    // MARK: Quick gestures

    private var quickGestures: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("The basics")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("All gestures") { runtime.studioTab = .guide }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .medium))
            }
            HStack(spacing: 10) {
                quickTile(symbol: "hand.raised", title: "Move", detail: "Open hand, move your wrist")
                quickTile(symbol: "cursorarrow.click", title: "Click", detail: "Dip your index finger")
                quickTile(symbol: "arrow.up.and.down", title: "Scroll", detail: "Two fingers up, tilt")
                quickTile(symbol: "pause.circle", title: "Pause", detail: "Make a fist")
            }
        }
    }

    private func quickTile(symbol: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .airCard(padding: 11)
    }
}

// MARK: - Guide

struct GuidePage: View {
    @ObservedObject var runtime: SpikeRuntime

    private struct Gesture: Identifiable {
        let symbol: String
        let name: String
        let how: String
        let does: String
        var id: String { name }
    }

    private var basics: [Gesture] {
        [
            Gesture(symbol: "hand.raised", name: "Move",
                    how: "Hold your hand open in front of the camera and move your wrist.",
                    does: "The pointer follows your hand. Small movements are enough."),
            Gesture(symbol: "cursorarrow.click", name: "Click",
                    how: "Quickly dip your index finger down and back up.",
                    does: "Clicks where the pointer is."),
            Gesture(symbol: "cursorarrow.click.2", name: "Double-click",
                    how: "Dip your index finger twice, quickly.",
                    does: "Opens files and selects words."),
            Gesture(symbol: "contextualmenu.and.cursorarrow", name: "Right-click",
                    how: "Dip your little finger.",
                    does: "Opens the menu for what's under the pointer."),
            Gesture(symbol: "hand.draw", name: "Drag",
                    how: "Dip your index finger and keep it down, move, then lift it.",
                    does: "Moves files, windows and sliders."),
            Gesture(symbol: "arrow.up.and.down", name: "Scroll",
                    how: "Raise two fingers (✌️) and tilt your hand up, down or sideways.",
                    does: "Scrolls faster the further you tilt. Open your hand to stop."),
        ]
    }

    private var more: [Gesture] {
        var list = [
            Gesture(symbol: "circle.grid.2x2", name: "Shortcut wheel",
                    how: "Pinch thumb and index together (👌) and hold. Move toward a shortcut and let go.",
                    does: "Runs that shortcut. Let go in the middle, or make a fist, to cancel."),
            Gesture(symbol: "pause.circle", name: "Pause",
                    how: "Make a fist. Move your hand, then open it again.",
                    does: "The pointer stays put, so you can reposition your hand."),
            Gesture(symbol: "lock", name: "Lock and unlock",
                    how: "Hold a fist for about a second.",
                    does: "Locks hand control so your hand is ignored. Hold a fist again to unlock."),
        ]
        if runtime.enableTripleDipDictation {
            list.insert(
                Gesture(symbol: "mic", name: "Dictate",
                        how: "Dip your index finger three times, quickly.",
                        does: "Starts or stops macOS dictation."),
                at: 1
            )
        }
        return list
    }

    /// Wheel slices clockwise from the top, with plain descriptions.
    private var wheelItems: [(SystemShortcutAction, String, String)] {
        let positions = ["Top", "Top right", "Right", "Bottom right", "Bottom", "Bottom left", "Left", "Top left"]
        return zip(RadialWheelGeometry.defaultActions, positions).map { action, position in
            (action, position, Self.plainDescription(action))
        }
    }

    private static func plainDescription(_ action: SystemShortcutAction) -> String {
        switch action {
        case .missionControl: return "See all open windows"
        case .appExpose: return "See the current app's windows"
        case .previousSpace: return "Previous desktop"
        case .nextSpace: return "Next desktop"
        case .switchLastApp: return "Back to the last app"
        case .navigateBack: return "Go back (browser, Finder)"
        case .showDesktop: return "Show the desktop"
        case .dictationFn: return "Start or stop dictation"
        case .commandBar: return "Open the command bar"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("The basics", basics)
            section("More gestures", more)
            wheelSection
            keysSection
            tipsSection
        }
    }

    private func section(_ title: String, _ gestures: [Gesture]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(gestures) { gesture in
                    gestureCard(gesture)
                }
            }
        }
    }

    private func gestureCard(_ gesture: Gesture) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: gesture.symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(AirDesign.signal)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(gesture.name)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Text(gesture.how)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Text(gesture.does)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .airCard(padding: 13)
    }

    private var wheelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What's on the shortcut wheel")
                .font(.system(size: 13, weight: .semibold))
            VStack(spacing: 0) {
                ForEach(Array(wheelItems.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 12) {
                        Image(systemName: item.0.symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 22)
                        Text(item.2)
                            .font(.system(size: 12.5))
                        Spacer()
                        Text(item.1)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 7)
                    if index < wheelItems.count - 1 {
                        Divider().opacity(0.5)
                    }
                }
            }
            .airCard(padding: 12)
            Text("You can also open the wheel with ⌃⌥R, or with the shortcut button at the top of the screen.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private var keysSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keyboard")
                .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                keyRow("⌃⌥Esc", "Stop hand control right away")
                keyRow("⌃⌥R", "Open or close the shortcut wheel")
            }
            .airCard(padding: 12)
        }
    }

    private func keyRow(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            Text(text)
                .font(.system(size: 12.5))
        }
    }

    private var tipsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tips")
                .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) {
                tip("sun.max", "Good light on your hand helps the most.")
                tip("ruler", "Keep your hand about an arm's length from the camera, fully in view.")
                tip("keyboard", "Gestures pause while you type, and step aside when you use your real mouse or trackpad.")
                tip("slider.horizontal.3", "If clicks feel too easy or too hard, tune AirControl to your hand on the Home tab.")
            }
            .airCard(padding: 12)
        }
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Settings

struct SettingsPage: View {
    @ObservedObject var runtime: SpikeRuntime

    var body: some View {
        Form {
            Section("Pointer") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Speed")
                    Slider(value: $runtime.trackpadSensitivity, in: 0.8...5.0) {
                        EmptyView()
                    } minimumValueLabel: {
                        Text("Slower").font(.system(size: 11)).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Faster").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                }
                Picker("Movement", selection: $runtime.reachProfile) {
                    Text("Small wrist movements").tag(CursorReachProfile.compact)
                    Text("Bigger hand movements").tag(CursorReachProfile.standard)
                }
                Picker(selection: $runtime.aimAssistStrength) {
                    Text("Off").tag(AimAssistStrength.off)
                    Text("Gentle").tag(AimAssistStrength.subtle)
                    Text("Strong").tag(AimAssistStrength.strong)
                } label: {
                    Text("Aim assist")
                    Text("Slows the pointer over buttons so they're easier to hit.")
                }
            }

            Section("Clicking") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("How far to dip your finger to click")
                    Slider(value: $runtime.indexDipThreshold, in: CalibrationProfile.dipThresholdRange) {
                        EmptyView()
                    } minimumValueLabel: {
                        Text("Further").font(.system(size: 11)).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Less").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                }
                LabeledContent {
                    HStack {
                        if runtime.savedCalibration != nil {
                            Button("Reset") { runtime.resetCalibration() }
                        }
                        Button(runtime.savedCalibration == nil ? "Tune to My Hand" : "Tune Again") {
                            runtime.studioTab = .home
                            runtime.startCalibration()
                        }
                    }
                } label: {
                    Text("Tune to your hand")
                    Text(runtime.savedCalibration?.summaryText ?? "Sets clicks and pinches from your own hand in about 10 seconds.")
                }
                Toggle("Click sound", isOn: $runtime.enableClickSound)
            }

            Section("Gestures") {
                Toggle(isOn: $runtime.enableRadialPinch) {
                    Text("Shortcut wheel")
                    Text("Pinch thumb and index and hold to open it.")
                }
                Toggle(isOn: $runtime.enableTripleDipDictation) {
                    Text("Dictate with three dips")
                    Text("Three quick index dips start or stop dictation.")
                }
                Toggle(isOn: $runtime.pauseGesturesWhileTyping) {
                    Text("Pause while typing")
                    Text("Ignores your hand for a moment after each key press.")
                }
            }

            Section("Hand cursor") {
                Toggle(isOn: $runtime.showCursorRing) {
                    Text("Show the hand cursor")
                    Text("A ring around the pointer that shows clicks and drags.")
                }
                if runtime.showCursorRing {
                    LabeledContent("Style") {
                        HStack(spacing: 8) {
                            ForEach(CursorStyle.allCases) { style in
                                cursorStyleTile(style)
                            }
                        }
                    }
                    LabeledContent("Color") {
                        HStack(spacing: 7) {
                            ForEach(CursorAccent.allCases) { accent in
                                Button {
                                    runtime.cursorAccent = accent
                                } label: {
                                    Circle()
                                        .fill(accent.color)
                                        .frame(width: 16, height: 16)
                                        .padding(2.5)
                                        .overlay(Circle().strokeBorder(
                                            runtime.cursorAccent == accent ? Color.primary.opacity(0.75) : .clear,
                                            lineWidth: 1.5
                                        ))
                                }
                                .buttonStyle(.plain)
                                .help(accent.displayName)
                            }
                        }
                    }
                    Picker("Trail", selection: $runtime.cursorTrail) {
                        ForEach(CursorTrail.allCases) { trail in
                            Text(trail.displayName).tag(trail)
                        }
                    }
                }
            }

            Section("Shortcut button") {
                Toggle(isOn: $runtime.showShortcutOverlay) {
                    Text("Show the shortcut button")
                    Text("A small button at the top of the screen. Hover over it to open the shortcut wheel.")
                }
                if runtime.showShortcutOverlay {
                    Button("Move It Back to the Top") { runtime.radialWheel.resetOrbPosition() }
                }
            }

            Section("Camera") {
                Picker("Camera", selection: Binding(
                    get: { runtime.selectedCameraID },
                    set: { runtime.selectCamera($0) }
                )) {
                    ForEach(runtime.availableCameras) { camera in
                        Text(camera.name).tag(camera.id)
                    }
                }
            }

            if runtime.updater.isAvailable {
                Section("Updates") {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { runtime.updater.automaticallyChecks },
                        set: {
                            // The updater isn't observable: redraw the toggle ourselves.
                            runtime.objectWillChange.send()
                            runtime.updater.automaticallyChecks = $0
                        }
                    ))
                    Button("Check Now") { runtime.updater.checkForUpdates() }
                }
            }

            Section("About") {
                LabeledContent("Version", value: Self.versionText)
                HStack(spacing: 16) {
                    Link("Website", destination: URL(string: "https://aircontrol.tinychaos.lol")!)
                    Link("Privacy", destination: URL(string: "https://aircontrol.tinychaos.lol/privacy/")!)
                    Link("Help", destination: URL(string: "https://aircontrol.tinychaos.lol/help/")!)
                }
            }
        }
        .formStyle(.grouped)
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private func cursorStyleTile(_ style: CursorStyle) -> some View {
        let selected = runtime.cursorStyle == style
        return Button {
            runtime.cursorStyle = style
        } label: {
            VStack(spacing: 4) {
                CursorStylePreview(style: style, accent: runtime.cursorAccent, trail: runtime.cursorTrail)
                    .frame(width: 64, height: 46)
                    .background(AirDesign.stageBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(style.displayName)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .padding(3)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? runtime.cursorAccent.color.opacity(0.85) : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(style.displayName): \(style.tagline)")
    }
}
