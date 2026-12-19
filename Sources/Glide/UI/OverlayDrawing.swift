import AppKit
import QuartzCore
import GlideCore

/// A resolved, screen-aware layout of one annotation in Quartz global coordinates.
///
/// Computed once per annotation (and again when displays change), then instantiated as
/// a layer tree on every overlay window whose screen it touches.
struct OverlayAnnotationPlan {
    enum Element {
        /// A stroked path, optionally "drawn on" (strokeEnd 0 → 1) when it appears.
        case stroke(CGPath, width: CGFloat, drawOn: Bool)
        /// A translucent filled shape with a thin outline.
        case fill(CGPath, fillAlpha: CGFloat, strokeWidth: CGFloat)
        /// A small single-line label in a capsule.
        case pill(String, frame: CGRect)
        /// A wrapped text bubble (rounded rect that follows light / dark appearance).
        case bubble(String, frame: CGRect)
    }

    var kind: Annotation.Kind = .note
    var step: Int?
    var elements: [Element]
    var color: NSColor
    /// Everything drawn, in Quartz global points (used to pick which screens show it).
    var bounds: CGRect
}

/// Layout and layer construction for overlay drawings. All geometry is Quartz global
/// (origin top-left of the primary display, y down); the hosting container maps it to
/// each window.
@MainActor
enum OverlayDrawing {
    static let labelFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    static let noteFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let presentationLabelFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    static let presentationNoteFont = NSFont.systemFont(ofSize: 15, weight: .regular)

    private static let labelMaxWidth: CGFloat = 260
    private static let noteMaxWidth: CGFloat = 320
    private static let notePadding = CGSize(width: 12, height: 9)
    private static let screenMargin: CGFloat = 8

    @MainActor
    private struct DrawingStyle {
        var step: Int?
        var markerWidth: CGFloat { step.map { max(17, 7 + CGFloat(String($0).count) * 7) } ?? 6 }
        let labelFont: NSFont
        let noteFont: NSFont
        let pillPadding: CGSize
        let strokeWidth: CGFloat
        let boxStrokeWidth: CGFloat
        let fillAlpha: CGFloat
        let fillStrokeWidth: CGFloat
        let arrowHeadLength: CGFloat
        let arrowTailPillGap: CGFloat
        let haloWidthDelta: CGFloat
        let haloColor: CGColor
        let pillBorderColor: CGColor
        let pillBorderWidth: CGFloat
        let pillShadowOpacity: Float
        let noteBorderWidth: CGFloat
        let noteShadowOpacity: Float
        let noteShadowRadius: CGFloat

        static let normal = DrawingStyle(
            labelFont: OverlayDrawing.labelFont,
            noteFont: OverlayDrawing.noteFont,
            pillPadding: CGSize(width: 8, height: 4),
            strokeWidth: 2.6,
            boxStrokeWidth: 2.2,
            fillAlpha: 0.17,
            fillStrokeWidth: 0.7,
            arrowHeadLength: 14,
            arrowTailPillGap: 7,
            haloWidthDelta: 2,
            haloColor: NSColor.black.withAlphaComponent(0.2).cgColor,
            pillBorderColor: NSColor.white.withAlphaComponent(0.18).cgColor,
            pillBorderWidth: 0.5,
            pillShadowOpacity: 0,
            noteBorderWidth: 0.5,
            noteShadowOpacity: 0.22,
            noteShadowRadius: 12
        )

        static let presentation = DrawingStyle(
            labelFont: OverlayDrawing.presentationLabelFont,
            noteFont: OverlayDrawing.presentationNoteFont,
            pillPadding: CGSize(width: 10, height: 5),
            strokeWidth: 3.5,
            boxStrokeWidth: 3.0,
            fillAlpha: 0.22,
            fillStrokeWidth: 1.1,
            arrowHeadLength: 16,
            arrowTailPillGap: 10,
            haloWidthDelta: 2.5,
            haloColor: NSColor.black.withAlphaComponent(0.38).cgColor,
            pillBorderColor: NSColor.white.withAlphaComponent(0.24).cgColor,
            pillBorderWidth: 0.75,
            pillShadowOpacity: 0.28,
            noteBorderWidth: 0.75,
            noteShadowOpacity: 0.30,
            noteShadowRadius: 14
        )

        static func resolve(presentationMode: Bool) -> DrawingStyle {
            presentationMode ? .presentation : .normal
        }
    }

    // MARK: - Planning

    /// Lays out an annotation, or returns nil when it has nothing to anchor to.
    static func plan(for annotation: ResolvedAnnotation, presentationMode: Bool = false,
                     avoiding occupied: [CGRect] = [], step: Int? = nil) -> OverlayAnnotationPlan? {
        var style = DrawingStyle.resolve(presentationMode: presentationMode)
        style.step = step
        let color = annotation.color ?? Brand.accent
        let label = annotation.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (label?.isEmpty ?? true) ? nil : label
        // Pills are single-line; notes keep their line breaks.
        var pillText = text?.replacingOccurrences(of: "\n", with: " ")
        if step != nil {
            pillText = pillText?.replacingOccurrences(
                of: #"(?i)^(?:krok\s+|step\s+)?\d{1,3}[.):]\s+(?=\S)"#, with: "", options: .regularExpression)
        }
        let anchor = annotation.rect ?? annotation.points.first.map {
            CGRect(x: $0.x - 20, y: $0.y - 20, width: 40, height: 40)
        }

        var elements: [OverlayAnnotationPlan.Element] = []
        switch annotation.kind {
        case .circle:
            guard let rect = anchor else { return nil }
            let oval = rect.insetBy(dx: -8, dy: -8)
            elements.append(.stroke(CGPath(ellipseIn: oval, transform: nil), width: style.strokeWidth, drawOn: true))
            if let pillText {
                elements.append(.pill(pillText, frame: pillFrameBelowOrAbove(oval, text: pillText, style: style, avoiding: occupied)))
            }

        case .box:
            guard let rect = anchor else { return nil }
            let box = rect.insetBy(dx: -4, dy: -4)
            let path = CGMutablePath()
            let arm = min(20, min(box.width, box.height) * 0.38)
            let radius = min(9, arm * 0.65)
            for x in [box.minX, box.maxX] {
                for y in [box.minY, box.maxY] {
                    let dx = x == box.minX ? arm : -arm
                    let dy = y == box.minY ? arm : -arm
                    path.move(to: CGPoint(x: x + dx, y: y))
                    path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: x, y: y + dy), radius: radius)
                    path.addLine(to: CGPoint(x: x, y: y + dy))
                }
            }
            elements.append(.stroke(path, width: style.boxStrokeWidth, drawOn: false))
            if let pillText {
                elements.append(.pill(pillText, frame: pillFrameBelowOrAbove(box, text: pillText, style: style, avoiding: occupied)))
            }

        case .highlight:
            guard let rect = anchor else { return nil }
            let area = rect.insetBy(dx: -3, dy: -3)
            elements.append(.fill(CGPath(roundedRect: area, cornerWidth: 5, cornerHeight: 5, transform: nil),
                                  fillAlpha: style.fillAlpha, strokeWidth: style.fillStrokeWidth))
            if let pillText {
                elements.append(.pill(pillText, frame: pillFrameBelowOrAbove(area, text: pillText, style: style, avoiding: occupied)))
            }

        case .arrow:
            guard let rect = anchor else { return nil }
            elements.append(contentsOf: arrowElements(pointingAt: rect, label: pillText, style: style, avoiding: occupied))

        case .note:
            let body = text ?? ""
            guard !body.isEmpty else { return nil }
            elements.append(.bubble(body, frame: noteFrame(text: body, near: annotation.rect, style: style)))

        case .path:
            let points = annotation.points
            guard points.count >= 2 else {
                // A single point degrades to a small circle so the drawing is still visible.
                guard let rect = anchor else { return nil }
                elements.append(.stroke(CGPath(ellipseIn: rect.insetBy(dx: -4, dy: -4), transform: nil),
                                        width: style.strokeWidth, drawOn: true))
                break
            }
            let path = CGMutablePath()
            path.addLines(between: points)
            elements.append(.stroke(path, width: style.strokeWidth, drawOn: true))
            if let pillText, let last = points.last {
                let size = pillSize(for: pillText, style: style)
                let frame = CGRect(x: last.x + 10, y: last.y + 8, width: size.width, height: size.height)
                elements.append(.pill(pillText, frame: clamp(frame, into: visibleFrame(near: last))))
            }
        }

        let bounds = elements.reduce(CGRect.null) { acc, element in
            switch element {
            case let .stroke(path, width, _): return acc.union(path.boundingBoxOfPath.insetBy(dx: -width * 2, dy: -width * 2))
            case let .fill(path, _, width): return acc.union(path.boundingBoxOfPath.insetBy(dx: -width * 2, dy: -width * 2))
            case let .pill(_, frame), let .bubble(_, frame): return acc.union(frame)
            }
        }
        guard !bounds.isNull else { return nil }
        return OverlayAnnotationPlan(kind: annotation.kind, step: step, elements: elements, color: color, bounds: bounds)
    }

    // MARK: - Hit testing

    /// Whether `point` (Quartz) is on the drawing: bubbles and pills by frame, circles, boxes and
    /// highlights by their bounds (with 8 pt of slack), arrows and paths along the stroke (18 pt wide).
    static func hitTest(_ plan: OverlayAnnotationPlan, _ point: CGPoint) -> Bool {
        for element in plan.elements {
            switch element {
            case let .pill(_, frame), let .bubble(_, frame):
                if frame.contains(point) { return true }
            case let .stroke(path, _, _), let .fill(path, _, _):
                switch plan.kind {
                case .arrow, .path:
                    let band = path.copy(strokingWithWidth: 18, lineCap: .round, lineJoin: .round, miterLimit: 10)
                    if band.contains(point) { return true }
                case .circle, .box, .highlight, .note:
                    if path.boundingBoxOfPath.insetBy(dx: -8, dy: -8).contains(point) { return true }
                }
            }
        }
        return false
    }

    /// Where the remove button sits (Quartz center): the drawing's upper-left corner, kept 4 pt inside the
    /// visible frame with room for the 22 pt button.
    static func dismissAnchor(for plan: OverlayAnnotationPlan, visibleFrame: CGRect) -> CGPoint {
        let half: CGFloat = 11
        let inset: CGFloat = 4
        var point = CGPoint(x: plan.bounds.minX + 2, y: plan.bounds.minY + 2)
        let minX = visibleFrame.minX + inset + half, maxX = visibleFrame.maxX - inset - half
        let minY = visibleFrame.minY + inset + half, maxY = visibleFrame.maxY - inset - half
        if minX <= maxX { point.x = min(max(point.x, minX), maxX) }
        if minY <= maxY { point.y = min(max(point.y, minY), maxY) }
        return point
    }

    /// An arrow approaching the rect's center from the first direction with room on screen;
    /// the tip stops just short of the rect's edge and the label sits at the tail.
    private static func arrowElements(pointingAt rect: CGRect, label: String?, style: DrawingStyle,
                                      avoiding occupied: [CGRect]) -> [OverlayAnnotationPlan.Element] {
        let screen = visibleFrame(near: rect.center)
        let length: CGFloat = 84
        let gap: CGFloat = 6
        let labelSize = label.map { pillSize(for: $0, style: style) } ?? .zero
        // Unit vectors pointing from the target toward the tail; up-left first.
        let directions: [CGVector] = [
            CGVector(dx: -0.62, dy: -0.78), CGVector(dx: 0.62, dy: -0.78),
            CGVector(dx: -0.62, dy: 0.78), CGVector(dx: 0.62, dy: 0.78),
            CGVector(dx: -1, dy: 0), CGVector(dx: 1, dy: 0),
            CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: 1),
        ]

        func layout(_ d: CGVector) -> (tip: CGPoint, tail: CGPoint, label: CGRect?) {
            let halfW = max(rect.width / 2, 1), halfH = max(rect.height / 2, 1)
            let tx = d.dx == 0 ? CGFloat.infinity : halfW / abs(d.dx)
            let ty = d.dy == 0 ? CGFloat.infinity : halfH / abs(d.dy)
            let toEdge = min(tx, ty) + gap
            let tip = CGPoint(x: rect.midX + d.dx * toEdge, y: rect.midY + d.dy * toEdge)
            let tail = CGPoint(x: tip.x + d.dx * length, y: tip.y + d.dy * length)
            guard label != nil else { return (tip, tail, nil) }
            // Push the pill's center out along the direction until its edge clears the tail.
            let reach = min(d.dx == 0 ? .infinity : (labelSize.width / 2) / abs(d.dx),
                            d.dy == 0 ? .infinity : (labelSize.height / 2) / abs(d.dy)) + style.arrowTailPillGap
            let center = CGPoint(x: tail.x + d.dx * reach, y: tail.y + d.dy * reach)
            let frame = CGRect(x: center.x - labelSize.width / 2, y: center.y - labelSize.height / 2,
                               width: labelSize.width, height: labelSize.height)
            return (tip, tail, frame)
        }

        let usable = screen.insetBy(dx: screenMargin, dy: screenMargin)
        let candidates = directions.map(layout).filter { candidate in
            usable.contains(candidate.tail) && (candidate.label.map { usable.contains($0) } ?? true)
        }
        let chosen = candidates.first { candidate in
            !occupied.contains { candidate.label?.intersects($0) == true || $0.contains(candidate.tail) }
        } ?? candidates.first ?? layout(directions[0])

        let path = CGMutablePath()
        let dx = chosen.tip.x - chosen.tail.x, dy = chosen.tip.y - chosen.tail.y
        let control = CGPoint(x: chosen.tail.x + dx / 2 + dy * 0.18, y: chosen.tail.y + dy / 2 - dx * 0.18)
        path.move(to: chosen.tail)
        path.addQuadCurve(to: chosen.tip, control: control)
        let angle = atan2(control.y - chosen.tip.y, control.x - chosen.tip.x)
        let head = style.arrowHeadLength
        for spread in [CGFloat.pi * 28 / 180, -CGFloat.pi * 28 / 180] {
            path.move(to: chosen.tip)
            path.addLine(to: CGPoint(x: chosen.tip.x + cos(angle + spread) * head,
                                     y: chosen.tip.y + sin(angle + spread) * head))
        }
        var elements: [OverlayAnnotationPlan.Element] = [.stroke(path, width: style.strokeWidth, drawOn: true)]
        if let label, let frame = chosen.label {
            elements.append(.pill(label, frame: clamp(frame, into: screen)))
        }
        return elements
    }

    private static func pillFrameBelowOrAbove(_ shape: CGRect, text: String, style: DrawingStyle,
                                              avoiding occupied: [CGRect]) -> CGRect {
        let screen = visibleFrame(near: shape.center)
        let size = pillSize(for: text, style: style)
        let gap: CGFloat = style.pillShadowOpacity > 0 ? 8 : 6
        let x = shape.midX - size.width / 2, y = shape.midY - size.height / 2
        let frames = [CGPoint(x: x, y: shape.maxY + gap), CGPoint(x: x, y: shape.minY - gap - size.height),
                      CGPoint(x: shape.maxX + gap, y: y), CGPoint(x: shape.minX - gap - size.width, y: y)]
            .map { clamp(CGRect(origin: $0, size: size), into: screen) }
        let clear = frames.filter { !$0.intersects(shape) }
        for frame in clear {
            guard let collision = occupied.first(where: { $0.intersects(frame) }) else { return frame }
            // Slide along the same edge before putting the caption over the next control.
            guard frame.maxY < shape.minY || frame.minY > shape.maxY else { continue }
            for dx in [collision.maxX + gap - frame.minX, collision.minX - gap - frame.maxX] {
                let shifted = frame.offsetBy(dx: dx, dy: 0)
                if shifted.minX < shape.midX, shifted.maxX > shape.midX,
                   screen.insetBy(dx: screenMargin, dy: screenMargin).contains(shifted),
                   !occupied.contains(where: { $0.intersects(shifted) }) { return shifted }
            }
        }
        // Wide numbered captions can exhaust all four sides of a tightly spaced pair.
        let neighbors = occupied.filter { $0.minX < frames[0].maxX && $0.maxX > frames[0].minX }
        if let top = neighbors.map(\.minY).min(), let bottom = neighbors.map(\.maxY).max() {
            for y in [min(top, shape.minY) - gap - size.height, max(bottom, shape.maxY) + gap] {
                let frame = CGRect(x: frames[0].minX, y: y, width: size.width, height: size.height)
                if screen.insetBy(dx: screenMargin, dy: screenMargin).contains(frame) { return frame }
            }
        }
        return clear.first ?? frames[0]
    }

    /// Next to the rect (right, left, below, above — first that fits), or near the top
    /// center of the main screen when there is no rect.
    private static func noteFrame(text: String, near rect: CGRect?, style: DrawingStyle) -> CGRect {
        let size = noteSize(for: text, style: style)
        guard let rect else {
            let screen = mainVisibleFrame()
            return clamp(CGRect(x: screen.midX - size.width / 2, y: screen.minY + 24,
                                width: size.width, height: size.height), into: screen)
        }
        let screen = visibleFrame(near: rect.center)
        let gap: CGFloat = 12
        let candidates = [
            CGRect(x: rect.maxX + gap, y: rect.midY - size.height / 2, width: size.width, height: size.height),
            CGRect(x: rect.minX - gap - size.width, y: rect.midY - size.height / 2, width: size.width, height: size.height),
            CGRect(x: rect.midX - size.width / 2, y: rect.maxY + gap, width: size.width, height: size.height),
            CGRect(x: rect.midX - size.width / 2, y: rect.minY - gap - size.height, width: size.width, height: size.height),
        ]
        let usable = screen.insetBy(dx: screenMargin, dy: screenMargin)
        // Prefer a side where the bubble fits horizontally/vertically after clamping along the other axis.
        let fitting = candidates.enumerated().first { index, frame in
            index < 2 ? (frame.minX >= usable.minX && frame.maxX <= usable.maxX)
                      : (frame.minY >= usable.minY && frame.maxY <= usable.maxY)
        }?.element
        return clamp(fitting ?? candidates[0], into: screen)
    }

    // MARK: - Measuring

    static func pillSize(for text: String, presentationMode: Bool = false) -> CGSize {
        pillSize(for: text, style: .resolve(presentationMode: presentationMode))
    }

    private static func pillSize(for text: String, style: DrawingStyle) -> CGSize {
        let textSize = measure(text, font: style.labelFont, maxWidth: .greatestFiniteMagnitude)
        return CGSize(width: min(textSize.width, labelMaxWidth) + style.pillPadding.width * 2 + style.markerWidth + 6,
                      height: lineHeight(style.labelFont) + style.pillPadding.height * 2)
    }

    private static func noteSize(for text: String, style: DrawingStyle) -> CGSize {
        let textSize = measure(text, font: style.noteFont, maxWidth: noteMaxWidth - notePadding.width * 2,
                               paragraph: noteParagraph)
        let maxHeight = max(80, mainVisibleFrame().height * 0.6)
        return CGSize(width: textSize.width + notePadding.width * 2,
                      height: min(textSize.height + notePadding.height * 2, maxHeight))
    }

    /// Notes read with a little air between lines.
    private static let noteParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        return style
    }()

    private static func measure(_ text: String, font: NSFont, maxWidth: CGFloat, paragraph: NSParagraphStyle? = nil) -> CGSize {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if let paragraph { attributes[.paragraphStyle] = paragraph }
        let rect = NSAttributedString(string: text, attributes: attributes).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        // CATextLayer lays out slightly wider than NSString measuring; leave a little slack.
        return CGSize(width: ceil(rect.width) + 2, height: ceil(rect.height) + 1)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    // MARK: - Screens

    /// The visible frame (Quartz) of the screen containing `point`, or the nearest screen.
    static func visibleFrame(near point: CGPoint) -> CGRect {
        let screens = NSScreen.screens
        let screen = ScreenGeometry.screen(containingQuartz: point) ?? screens.min { a, b in
            distance(from: point, to: ScreenGeometry.quartzFrame(of: a)) < distance(from: point, to: ScreenGeometry.quartzFrame(of: b))
        }
        guard let screen else { return CGRect(x: 0, y: 0, width: 1440, height: 900) }
        return ScreenGeometry.quartzRect(fromCocoa: screen.visibleFrame)
    }

    private static func mainVisibleFrame() -> CGRect {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return CGRect(x: 0, y: 0, width: 1440, height: 900) }
        return ScreenGeometry.quartzRect(fromCocoa: screen.visibleFrame)
    }

    private static func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    /// Shifts `frame` so it lies inside `screen` (minus a margin), keeping its size when possible.
    static func clamp(_ frame: CGRect, into screen: CGRect) -> CGRect {
        let bounds = screen.insetBy(dx: screenMargin, dy: screenMargin)
        guard bounds.width > 0, bounds.height > 0 else { return frame }
        var f = frame
        f.origin.x = min(max(f.minX, bounds.minX), max(bounds.minX, bounds.maxX - f.width))
        f.origin.y = min(max(f.minY, bounds.minY), max(bounds.minY, bounds.maxY - f.height))
        return f
    }

    // MARK: - Layers

    /// Builds a layer tree for `plan` in the host container's (Quartz global) coordinates.
    static func makeLayer(for plan: OverlayAnnotationPlan, scale: CGFloat, animated: Bool,
                          presentationMode: Bool = false) -> CALayer {
        var style = DrawingStyle.resolve(presentationMode: presentationMode)
        style.step = plan.step
        let group = CALayer()
        group.frame = .zero
        let color = plan.color.cgColor
        let drawOn = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let now = CACurrentMediaTime()

        for element in plan.elements {
            switch element {
            case let .stroke(path, width, isDrawOn):
                // A faint dark halo under the colored stroke keeps it legible on any background.
                let halo = shapeLayer(path: path, stroke: style.haloColor, width: width + style.haloWidthDelta, scale: scale)
                let line = shapeLayer(path: path, stroke: color, width: width, scale: scale)
                group.addSublayer(halo)
                group.addSublayer(line)
                if drawOn && isDrawOn {
                    let duration = drawOnDuration(for: path)
                    for layer in [halo, line] {
                        let anim = CABasicAnimation(keyPath: "strokeEnd")
                        anim.fromValue = 0
                        anim.toValue = 1
                        anim.duration = duration
                        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        layer.add(anim, forKey: "drawOn")
                    }
                }

            case let .fill(path, fillAlpha, width):
                let shape = shapeLayer(path: path, stroke: plan.color.withAlphaComponent(0.65).cgColor, width: width, scale: scale)
                shape.fillColor = plan.color.withAlphaComponent(fillAlpha).cgColor
                group.addSublayer(shape)

            case let .pill(text, frame):
                let pill = pillLayer(text: text, frame: frame, color: plan.color, scale: scale, style: style)
                group.addSublayer(pill)
                if animated { fadeIn(pill, duration: 0.15, delay: drawOn ? 0.12 : 0, now: now) }

            case let .bubble(text, frame):
                group.addSublayer(bubbleLayer(text: text, frame: frame, color: plan.color, scale: scale, style: style))
            }
        }
        if animated { fadeIn(group, duration: 0.12, delay: 0, now: now) }
        return group
    }

    private static func shapeLayer(path: CGPath, stroke: CGColor, width: CGFloat, scale: CGFloat) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = .zero
        layer.path = path
        layer.fillColor = nil
        layer.strokeColor = stroke
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.contentsScale = scale
        return layer
    }

    private static func pillLayer(text: String, frame: CGRect, color: NSColor, scale: CGFloat, style: DrawingStyle) -> CALayer {
        let pill = CALayer()
        pill.frame = frame
        pill.contentsScale = scale
        pill.backgroundColor = NSColor(white: 0.09, alpha: 0.97).cgColor
        pill.cornerRadius = frame.height / 2
        pill.borderColor = style.pillBorderColor
        pill.borderWidth = style.pillBorderWidth
        if style.pillShadowOpacity > 0 {
            pill.shadowColor = NSColor.black.cgColor
            pill.shadowOpacity = style.pillShadowOpacity
            pill.shadowRadius = 4
            pill.shadowOffset = CGSize(width: 0, height: 2)
            pill.shadowPath = CGPath(roundedRect: frame.size.rect, cornerWidth: frame.height / 2, cornerHeight: frame.height / 2, transform: nil)
        }
        let dot = CALayer()
        let diameter: CGFloat = style.step == nil ? 6 : 17
        dot.frame = CGRect(x: style.pillPadding.width, y: (frame.height - diameter) / 2,
                           width: style.markerWidth, height: diameter)
        dot.cornerRadius = diameter / 2
        dot.backgroundColor = color.cgColor
        if let step = style.step {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
            let number = textLayer(String(step), font: font, color: legibleTextColor(on: color), wrapped: false, scale: scale)
            number.alignmentMode = .center
            number.frame = CGRect(x: 0, y: (diameter - lineHeight(font)) / 2, width: style.markerWidth, height: lineHeight(font))
            dot.addSublayer(number)
        }
        pill.addSublayer(dot)
        let height = lineHeight(style.labelFont)
        let label = textLayer(text, font: style.labelFont, color: .white, wrapped: false, scale: scale)
        let inset = style.pillPadding.width + style.markerWidth + 6
        label.frame = CGRect(x: inset, y: (frame.height - height) / 2,
                             width: frame.width - inset - style.pillPadding.width, height: height)
        pill.addSublayer(label)
        return pill
    }

    /// A note: a quiet rounded card in the system's light or dark look, with a soft shadow. The shadow is on
    /// an outer unclipped layer; the fill, hairline and text on an inner clipped one.
    private static func bubbleLayer(text: String, frame: CGRect, color: NSColor, scale: CGFloat, style: DrawingStyle) -> CALayer {
        let radius: CGFloat = 12
        var fill = NSColor.white, ink = NSColor.black, hairline = NSColor.black
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = NSApp.effectiveAppearance.uiIsDark
            fill = dark ? NSColor(white: 0.11, alpha: 0.92) : NSColor(white: 0.97, alpha: 0.95)
            ink = dark ? .white : NSColor(white: 0, alpha: 0.85)
            hairline = dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)
        }
        let outer = CALayer()
        outer.frame = frame
        outer.shadowColor = NSColor.black.cgColor
        outer.shadowOpacity = style.noteShadowOpacity
        outer.shadowRadius = style.noteShadowRadius
        // The overlay's container is flipped (y down): a positive offset drops the shadow below.
        outer.shadowOffset = CGSize(width: 0, height: 4)
        outer.shadowPath = CGPath(roundedRect: frame.size.rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let bubble = CALayer()
        bubble.frame = frame.size.rect
        bubble.backgroundColor = fill.cgColor
        bubble.cornerRadius = radius
        bubble.cornerCurve = .continuous
        bubble.borderColor = hairline.cgColor
        bubble.borderWidth = style.noteBorderWidth
        bubble.masksToBounds = true
        let label = textLayer(text, font: style.noteFont, color: ink, wrapped: true, scale: scale, paragraph: noteParagraph)
        label.frame = frame.size.rect.insetBy(dx: notePadding.width, dy: notePadding.height)
        bubble.addSublayer(label)
        outer.addSublayer(bubble)
        return outer
    }

    static func textLayer(_ text: String, font: NSFont, color: NSColor, wrapped: Bool, scale: CGFloat,
                          paragraph: NSParagraphStyle? = nil) -> CATextLayer {
        let layer = CATextLayer()
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let paragraph { attributes[.paragraphStyle] = paragraph }
        layer.string = NSAttributedString(string: text, attributes: attributes)
        layer.isWrapped = wrapped
        layer.truncationMode = .end
        layer.contentsScale = scale
        layer.alignmentMode = .left
        return layer
    }

    /// Debug (`--panel-snapshot`): renders annotations offscreen, the way the overlay builds them, to a PNG.
    static func debugRender(_ annotations: [ResolvedAnnotation], over background: NSColor, to url: URL,
                            presentationMode: Bool = false) -> String {
        let plans = annotations.compactMap { plan(for: $0, presentationMode: presentationMode) }
        guard !plans.isEmpty else { return "nothing to draw" }
        let canvas = plans.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -32, dy: -32).integral
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale),
                                         pixelsHigh: Int(canvas.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return "no bitmap" }
        // Same structure as an overlay window: unflipped root, flipped child, container in Quartz coordinates.
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: canvas.size)
        root.backgroundColor = background.cgColor
        let flipped = CALayer()
        flipped.isGeometryFlipped = true
        flipped.frame = root.bounds
        root.addSublayer(flipped)
        let container = CALayer()
        container.bounds = canvas
        container.position = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        flipped.addSublayer(container)
        for plan in plans {
            container.addSublayer(makeLayer(for: plan, scale: scale, animated: false, presentationMode: presentationMode))
        }
        let cg = context.cgContext
        cg.scaleBy(x: scale, y: scale)
        root.render(in: cg)
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else {
            return "could not write \(url.path)"
        }
        return "canvas \(canvas)"
    }

    /// Black or white, whichever contrasts more with `background` (WCAG relative luminance).
    static func legibleTextColor(on background: NSColor) -> NSColor {
        guard let c = background.usingColorSpace(.sRGB) else { return .white }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        let contrastWithWhite = 1.05 / (l + 0.05)
        let contrastWithBlack = (l + 0.05) / 0.05
        return contrastWithBlack > contrastWithWhite ? NSColor(white: 0.07, alpha: 1) : .white
    }

    private static func drawOnDuration(for path: CGPath) -> CFTimeInterval {
        let box = path.boundingBoxOfPath
        return min(0.6, max(0.25, Double(box.width + box.height) / 1800))
    }

    static func fadeIn(_ layer: CALayer, duration: CFTimeInterval, delay: CFTimeInterval, now: CFTimeInterval) {
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 0
        anim.toValue = 1
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if delay > 0 {
            anim.beginTime = now + delay
            anim.fillMode = .backwards
        }
        layer.add(anim, forKey: "fadeIn")
    }
}

private extension CGSize {
    var rect: CGRect { CGRect(origin: .zero, size: self) }
}
