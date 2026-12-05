import CoreGraphics
import SwiftUI

/// Architectural monochrome Hand Stage drawn from `HandFrame` landmarks.
/// Follows AirControl's restrained industrial aesthetic: warm graphite viewport, hairline Air Pad frame,
/// crisp alabaster skeleton, and Signal Vermilion active-gesture indication (no neon clutter).
public struct HandSkeletonPreviewView: View {
    public let frame: HandFrame?
    public let pinchThreshold: Double
    public let indexDipThreshold: Double
    public let pinkyDipThreshold: Double
    public let showActiveZone: Bool
    public let zoneLabel: String
    public let highlightMouseHand: Bool
    public let mouseHandStyle: MouseHandControlStyle
    public let highlightPenTip: Bool
    public let highlightIndexPointer: Bool
    public let activeZone: ActiveZone
    public let statusBadge: String?
    public let scrollOrigin: CGPoint?

    public init(
        frame: HandFrame?,
        pinchThreshold: Double,
        indexDipThreshold: Double = 0.72,
        pinkyDipThreshold: Double = 0.46,
        showActiveZone: Bool,
        zoneLabel: String = "AIR PAD",
        highlightMouseHand: Bool = false,
        mouseHandStyle: MouseHandControlStyle = .wholeHand,
        highlightPenTip: Bool = false,
        highlightIndexPointer: Bool = false,
        activeZone: ActiveZone = .default,
        statusBadge: String? = nil,
        scrollOrigin: CGPoint? = nil
    ) {
        self.frame = frame
        self.pinchThreshold = pinchThreshold
        self.indexDipThreshold = indexDipThreshold
        self.pinkyDipThreshold = pinkyDipThreshold
        self.showActiveZone = showActiveZone
        self.zoneLabel = zoneLabel
        self.highlightMouseHand = highlightMouseHand
        self.mouseHandStyle = mouseHandStyle
        self.highlightPenTip = highlightPenTip
        self.highlightIndexPointer = highlightIndexPointer
        self.activeZone = activeZone
        self.statusBadge = statusBadge
        self.scrollOrigin = scrollOrigin
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AirDesign.stageBackground)

            Canvas { context, size in
                // Subtle architectural dot grid
                let step: CGFloat = 18
                var y: CGFloat = step
                while y < size.height {
                    var x: CGFloat = step
                    while x < size.width {
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2)),
                            with: .color(Color.white.opacity(0.08))
                        )
                        x += step
                    }
                    y += step
                }

                if showActiveZone {
                    let zoneRect = CGRect(
                        x: activeZone.minX * size.width,
                        y: activeZone.minY * size.height,
                        width: (activeZone.maxX - activeZone.minX) * size.width,
                        height: (activeZone.maxY - activeZone.minY) * size.height
                    )
                    context.fill(
                        Path(roundedRect: zoneRect, cornerRadius: 8),
                        with: .color(Color.white.opacity(0.025))
                    )
                    context.stroke(
                        Path(roundedRect: zoneRect, cornerRadius: 8),
                        with: .color(Color.white.opacity(0.20)),
                        style: StrokeStyle(lineWidth: 1.0, dash: [4, 4])
                    )
                }

                guard let frame else { return }

                func pt(_ name: HandJointName) -> CGPoint? {
                    guard let j = frame.joint(name, minConfidence: 0.35) else { return nil }
                    return CGPoint(x: j.x * size.width, y: j.y * size.height)
                }

                let mouseMetrics = highlightMouseHand ? MouseHandEngine.measure(frame: frame, controlStyle: mouseHandStyle) : nil
                let isIndexFingerMode = highlightMouseHand && mouseHandStyle == .indexFinger
                let isScrollPose = mouseMetrics?.isScrollPose == true
                let isIndexDipped = !isIndexFingerMode && !isScrollPose && (mouseMetrics?.indexExtensionRatio ?? 1.0) <= indexDipThreshold
                let isIndexPinched = isIndexFingerMode && !isScrollPose && !(mouseMetrics?.isOpenHand ?? false)
                    && (mouseMetrics?.thumbIndexPinchRatio ?? 1.0) <= pinchThreshold
                let isPinkyDipped = !isScrollPose && (mouseMetrics?.pinkyExtensionRatio ?? 1.0) <= pinkyDipThreshold
                let isPointing = (highlightIndexPointer && IndexPointEngine.classifyPose(in: frame) == .pointing)
                    || (isIndexFingerMode && (mouseMetrics?.isIndexPointing == true))

                for (a, b) in Self.bonePairs {
                    guard let pa = pt(a), let pb = pt(b) else { continue }
                    let isIndexBone = (a == .indexMCP || a == .indexPIP || a == .indexDIP || b == .indexTip)
                    let isMiddleBone = (a == .middleMCP || a == .middlePIP || a == .middleDIP || b == .middleTip)
                    let isPinkyBone = (a == .littleMCP || a == .littlePIP || a == .littleDIP || b == .littleTip)

                    let color: Color
                    let width: CGFloat
                    if highlightMouseHand && isScrollPose && (isIndexBone || isMiddleBone) {
                        color = .white
                        width = 2.4
                    } else if isIndexFingerMode && isIndexBone {
                        color = isIndexPinched ? AirDesign.signal : (isPointing ? .white : Color.white.opacity(0.65))
                        width = (isIndexPinched || isPointing) ? 2.4 : 1.7
                    } else if highlightMouseHand && !isIndexFingerMode && isIndexBone {
                        color = isIndexDipped ? AirDesign.signal : Color.white.opacity(0.88)
                        width = isIndexDipped ? 2.6 : 1.9
                    } else if highlightMouseHand && isPinkyBone {
                        color = isPinkyDipped ? AirDesign.signal : Color.white.opacity(0.45)
                        width = isPinkyDipped ? 2.4 : 1.4
                    } else if isPointing && isIndexBone {
                        color = .white
                        width = 2.2
                    } else {
                        color = Color.white.opacity(0.38)
                        width = 1.4
                    }

                    var path = Path()
                    path.move(to: pa)
                    path.addLine(to: pb)
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
                }

                // Pinch bridge in pinch-based and index-finger modes
                if (!highlightMouseHand || isIndexFingerMode), let thumb = pt(.thumbTip), let index = pt(.indexTip) {
                    let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip) ?? 1.0
                    let bridgeColor: Color = ratio <= pinchThreshold ? AirDesign.signal : Color.white.opacity(0.28)
                    var bridge = Path()
                    bridge.move(to: thumb)
                    bridge.addLine(to: index)
                    context.stroke(
                        bridge,
                        with: .color(bridgeColor),
                        style: StrokeStyle(
                            lineWidth: ratio <= pinchThreshold ? 2.2 : 1.0,
                            dash: ratio <= pinchThreshold ? [] : [3, 3]
                        )
                    )
                }

                for name in HandJointName.allCases {
                    guard let p = pt(name) else { continue }
                    let isTip = name == .thumbTip || name == .indexTip || name == .middleTip || name == .littleTip
                    let radius: CGFloat = isTip ? 3.0 : 1.8
                    let color: Color
                    if highlightMouseHand {
                        if isScrollPose && (name == .indexTip || name == .middleTip) {
                            color = AirDesign.signal
                        } else if name == .indexTip {
                            color = (isIndexDipped || isIndexPinched) ? AirDesign.signal : .white
                        } else if isIndexFingerMode && name == .thumbTip {
                            color = isIndexPinched ? AirDesign.signal : Color.white.opacity(0.85)
                        } else if name == .littleTip {
                            color = isPinkyDipped ? AirDesign.signal : Color.white.opacity(0.70)
                        } else {
                            color = Color.white.opacity(0.70)
                        }
                    } else {
                        color = (name == .thumbTip || name == .indexTip) ? AirDesign.signal : Color.white.opacity(0.75)
                    }
                    let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                }

                let trackedPoint: CGPoint?
                if isIndexFingerMode && !isScrollPose {
                    trackedPoint = frame.indexFingerTrackpadAnchor(minConfidence: 0.35) ?? frame.indexPointerPoint(minConfidence: 0.35)
                } else if highlightIndexPointer {
                    trackedPoint = frame.indexPointerPoint(minConfidence: 0.35)
                } else if highlightPenTip {
                    trackedPoint = frame.penTipPoint(minConfidence: 0.35)
                } else {
                    trackedPoint = frame.knuckleBarCentroid(minConfidence: 0.35)
                        ?? frame.rigidPalmCentroid(minConfidence: 0.35)
                        ?? frame.anchorPoint(minConfidence: 0.35)
                }

                if let anchor = trackedPoint {
                    let p = CGPoint(x: anchor.x * size.width, y: anchor.y * size.height)
                    // Draw virtual joystick origin + tether while `✌️` scroll is active
                    if highlightMouseHand, isScrollPose, let origin = scrollOrigin {
                        let op = CGPoint(x: origin.x * size.width, y: origin.y * size.height)
                        let originRect = CGRect(x: op.x - 4.5, y: op.y - 4.5, width: 9, height: 9)
                        context.stroke(Path(ellipseIn: originRect), with: .color(Color.white.opacity(0.7)), lineWidth: 1.2)
                        var tether = Path()
                        tether.move(to: op)
                        tether.addLine(to: p)
                        context.stroke(tether, with: .color(AirDesign.signal), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    }
                    let rect = CGRect(x: p.x - 4.0, y: p.y - 4.0, width: 8, height: 8)
                    context.fill(Path(ellipseIn: rect), with: .color(isScrollPose ? AirDesign.signal : .white))
                    context.stroke(
                        Path(ellipseIn: rect.insetBy(dx: -2.2, dy: -2.2)),
                        with: .color(Color.white.opacity(0.35)),
                        lineWidth: 1.0
                    )
                }
            }

            if let badge = computedBadge {
                HStack(spacing: 5) {
                    Circle()
                        .fill(badge.isActive ? AirDesign.signal : Color.white.opacity(0.55))
                        .frame(width: 5.5, height: 5.5)
                    Text(badge.text)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.black.opacity(0.58), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .padding(8)
            } else if showActiveZone {
                Text(zoneLabel)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .padding(8)
            }

            if frame == nil {
                VStack(spacing: 6) {
                    Image(systemName: (highlightMouseHand && mouseHandStyle == .indexFinger) ? "hand.point.up.left" : "hand.raised")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.38))
                    Text((highlightMouseHand && mouseHandStyle == .indexFinger) ? "Point index finger in view" : "Raise open hand in view")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.48))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private var computedBadge: (text: String, isActive: Bool)? {
        if let statusBadge {
            return (statusBadge, true)
        }
        guard let frame else { return nil }
        if highlightMouseHand {
            let m = MouseHandEngine.measure(frame: frame, controlStyle: mouseHandStyle)
            if m.isParkedFist {
                return ("Fist · Hold to Lock", false)
            }
            if m.isScrollPose {
                return ("Scrolling", true)
            }
            if mouseHandStyle == .indexFinger {
                if m.isOpenHand, let pinch = m.thumbIndexPinchRatio, pinch <= 0.28 {
                    return ("Radial Wheel", true)
                }
                if !m.isOpenHand, let side = m.thumbSideTapRatio, side <= 0.22 {
                    return ("Thumb Tap", true)
                }
                if !m.isOpenHand, let pinch = m.thumbIndexPinchRatio, pinch <= pinchThreshold {
                    return ("Pinch Click", true)
                }
                if m.isOpenHand, let pnk = m.pinkyExtensionRatio, pnk <= pinkyDipThreshold {
                    return ("Right Click", true)
                }
                if m.isIndexPointing {
                    return ("Index Glide", false)
                }
                return ("Paused (Open)", false)
            }
            if let idx = m.indexExtensionRatio, idx <= indexDipThreshold {
                return ("Left Click", true)
            }
            if let pnk = m.pinkyExtensionRatio, pnk <= pinkyDipThreshold {
                return ("Right Click", true)
            }
            return ("Tracking", false)
        }
        if highlightIndexPointer {
            if let ratio = frame.pinchRatio(between: .thumbTip, and: .indexTip), ratio <= pinchThreshold {
                return ("Pinch", true)
            }
            switch IndexPointEngine.classifyPose(in: frame) {
            case .pointing: return ("Pointing", false)
            case .openPalm, .fist: return ("Paused", false)
            }
        }
        return nil
    }

    private static let bonePairs: [(HandJointName, HandJointName)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.wrist, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.wrist, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.wrist, .littleMCP), (.littleMCP, .littlePIP), (.littlePIP, .littleDIP), (.littleDIP, .littleTip),
        (.indexMCP, .middleMCP), (.middleMCP, .ringMCP), (.ringMCP, .littleMCP),
    ]
}
