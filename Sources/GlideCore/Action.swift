import CoreGraphics
import Foundation

/// Where an action points.
public enum Target: Equatable, Sendable {
    /// `#12` — element 12 from the most recent `<screen>` element list.
    case element(Int)
    /// `640,412` — a point in canvas pixels.
    case point(CGPoint)
}

public enum MouseButton: String, Equatable, Sendable {
    case left, right, middle
}

public enum KeyModifier: String, Equatable, Sendable, CaseIterable {
    case command, shift, option, control, function
}

/// One key press with modifiers, e.g. `cmd+shift+t`, optionally repeated (`tab*3`).
public struct KeyCombo: Equatable, Sendable {
    public var modifiers: [KeyModifier]
    /// Normalized key name understood by `KeyCodes` (e.g. "t", "return", "left", "f5", "=").
    public var key: String
    public var repeatCount: Int

    public init(modifiers: [KeyModifier] = [], key: String, repeatCount: Int = 1) {
        self.modifiers = modifiers
        self.key = key
        self.repeatCount = max(1, repeatCount)
    }

    public var displayName: String {
        let mods = modifiers.map { m -> String in
            switch m {
            case .command: return "⌘"
            case .shift: return "⇧"
            case .option: return "⌥"
            case .control: return "⌃"
            case .function: return "fn "
            }
        }.joined()
        let base = mods + key
        return repeatCount > 1 ? "\(base)×\(repeatCount)" : base
    }
}

/// An on-screen drawing the agent uses to point things out to the user.
public struct Annotation: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case circle, arrow, box, highlight, note, path
    }

    public var kind: Kind
    /// What the annotation refers to (element or canvas point), if any.
    public var target: Target?
    /// An explicit rectangle in canvas pixels (`box x,y,w,h`).
    public var rect: CGRect?
    /// Polyline points in canvas pixels (`draw x,y x,y ...`).
    public var points: [CGPoint]
    /// Text shown next to / inside the annotation (for `note`, the note text).
    public var label: String?
    /// Optional color name ("red") or hex ("#FF8800").
    public var color: String?

    public init(kind: Kind, target: Target? = nil, rect: CGRect? = nil, points: [CGPoint] = [],
                label: String? = nil, color: String? = nil) {
        self.kind = kind
        self.target = target
        self.rect = rect
        self.points = points
        self.label = label
        self.color = color
    }
}

/// One command from the model's reply. Each line of the reply is exactly one action.
public enum Action: Equatable, Sendable {
    case click(Target, button: MouseButton, count: Int, modifiers: [KeyModifier])
    case move(Target)
    case drag(from: Target, to: Target)
    /// Scroll by lines. `dy > 0` scrolls down (reveals content below), `dx > 0` scrolls right.
    /// With no target, scrolls wherever the mouse currently is.
    case scroll(Target?, dx: Int, dy: Int)
    /// Type text into whatever has keyboard focus. `\n` presses Return.
    case type(String)
    /// Replace the contents of a text element (focus it, select all, type).
    case set(Target, String)
    case key([KeyCombo])
    /// Launch/activate an app by name, or open a URL.
    case open(String)
    case wait(milliseconds: Int)
    /// End of this batch: Glide will send a fresh `<screen>` and the model continues.
    case look(screenshot: Bool)
    /// Show text to the user in the Glide panel.
    case say(String)
    case annotate(Annotation)
    case clearAnnotations
    /// Pause and ask the user to approve before running the following actions.
    case confirm(String)
    /// The task is complete.
    case done

    /// Control actions are handled by the agent loop and never reach the executor's input layer.
    public var isControl: Bool {
        switch self {
        case .look, .done: return true
        default: return false
        }
    }

    /// True for actions that change the UI or move the pointer (used to decide whether to keep looping).
    public var touchesUI: Bool {
        switch self {
        case .click, .move, .drag, .scroll, .type, .set, .key, .open: return true
        case .wait, .look, .say, .annotate, .clearAnnotations, .confirm, .done: return false
        }
    }

    /// What running this action would do. Builds on the exhaustive `touchesUI`.
    /// `confirm` counts as an effect: it only exists to approve one.
    /// A case added later without a deliberate place here is `.unknown`, which is always blocked.
    public var effectKind: EffectKind {
        if touchesUI { return .effect }
        switch self {
        case .wait, .done, .clearAnnotations: return .control
        case .look, .say, .annotate: return .guidance
        case .confirm: return .effect
        default: return .unknown
        }
    }

    /// The decision right before this action takes effect.
    public var effectDecision: EffectDecision {
        effectKind.decision
    }

    /// A short human-readable description, e.g. for the panel's activity line.
    public var shortDescription: String {
        switch self {
        case let .click(t, button, count, mods):
            var verb = count == 2 ? "Double-click" : count >= 3 ? "Triple-click" : "Click"
            if button == .right { verb = "Right-click" }
            let m = mods.isEmpty ? "" : " with " + KeyCombo(modifiers: mods, key: "").displayName
            return "\(verb) \(t.shortDescription)\(m)"
        case let .move(t): return "Move to \(t.shortDescription)"
        case let .drag(a, b): return "Drag \(a.shortDescription) → \(b.shortDescription)"
        case let .scroll(t, dx, dy):
            let dir = dy > 0 ? "down" : dy < 0 ? "up" : dx > 0 ? "right" : "left"
            let amount = max(abs(dx), abs(dy))
            return "Scroll \(dir) \(amount)" + (t.map { " at \($0.shortDescription)" } ?? "")
        case let .type(s): return "Type “\(s.truncatedForDisplay(40))”"
        case let .set(t, s): return "Set \(t.shortDescription) to “\(s.truncatedForDisplay(32))”"
        case let .key(combos): return "Press " + combos.map(\.displayName).joined(separator: " ")
        case let .open(s): return "Open \(s.truncatedForDisplay(48))"
        case let .wait(ms): return "Wait \(ms) ms"
        case let .look(shot): return shot ? "Take a screenshot" : "Look at the screen"
        case let .say(s): return s.truncatedForDisplay(60)
        case let .annotate(a): return "Draw \(a.kind.rawValue)" + (a.label.map { " “\($0.truncatedForDisplay(30))”" } ?? "")
        case .clearAnnotations: return "Clear drawings"
        case let .confirm(s): return "Confirm: \(s.truncatedForDisplay(60))"
        case .done: return "Done"
        }
    }

    /// "type", "set" or "key": the actions whose own descriptions show what is entered. Nil for the rest.
    public var textEntryKind: String? {
        switch self {
        case .type: return "type"
        case .set: return "set"
        case .key: return "key"
        default: return nil
        }
    }

    /// `uiActivityDescription` without the text that was to be entered, for a command that failed: the
    /// executor may have hidden that text.
    public var uiDescriptionWithoutText: String {
        switch self {
        case .type: return L10n.tr("executor.activity.type_unknown")
        case let .set(target, _): return L10n.format("executor.activity.set_hidden", target.shortDescription)
        case let .key(combos) where combos.contains(where: \.typesCharacter): return L10n.tr("executor.activity.type_unknown")
        default: return uiActivityDescription
        }
    }

    /// A short localized description for the user-facing panel's activity line.
    public var uiActivityDescription: String {
        switch self {
        case let .click(t, button, count, mods):
            let verb: String
            switch button {
            case .right: verb = L10n.tr("executor.activity.right_click")
            case .middle: verb = L10n.tr("executor.activity.middle_click")
            case .left:
                verb = count == 2 ? L10n.tr("executor.activity.double_click")
                    : count >= 3 ? L10n.tr("executor.activity.triple_click")
                    : L10n.tr("executor.activity.click")
            }
            let m = mods.isEmpty ? "" : L10n.format("executor.activity.with_mods", KeyCombo(modifiers: mods, key: "").displayName)
            return L10n.format("executor.activity.click_format", verb, t.shortDescription, m)
        case let .move(t):
            return L10n.format("executor.activity.move", t.shortDescription)
        case let .drag(a, b):
            return L10n.format("executor.activity.drag", a.shortDescription, b.shortDescription)
        case let .scroll(t, dx, dy):
            let amount = String(max(abs(dx), abs(dy)))
            let base: String
            if dy > 0 { base = L10n.format("executor.activity.scroll_down", amount) }
            else if dy < 0 { base = L10n.format("executor.activity.scroll_up", amount) }
            else if dx > 0 { base = L10n.format("executor.activity.scroll_right", amount) }
            else { base = L10n.format("executor.activity.scroll_left", amount) }
            return t.map { L10n.format("executor.activity.scroll_in", base, $0.shortDescription) } ?? base
        case let .type(s):
            return L10n.format("executor.activity.type_text", s.truncatedForDisplay(40))
        case let .set(t, s):
            return L10n.format("executor.activity.set_text", t.shortDescription, s.truncatedForDisplay(32))
        case let .key(combos):
            return L10n.format("executor.activity.key", combos.map(\.displayName).joined(separator: " "))
        case let .open(s):
            return L10n.format("executor.activity.open", s.truncatedForDisplay(48))
        case let .wait(ms):
            return L10n.format("executor.activity.wait", String(ms))
        case let .look(shot):
            return shot ? L10n.tr("executor.activity.look_shot") : L10n.tr("executor.activity.look")
        case let .say(s):
            return s.truncatedForDisplay(60)
        case let .annotate(a):
            if let label = a.label {
                return L10n.format("executor.activity.draw_labeled", a.kind.rawValue, label.truncatedForDisplay(30))
            }
            return L10n.format("executor.activity.draw", a.kind.rawValue)
        case .clearAnnotations:
            return L10n.tr("executor.activity.clear_drawings")
        case let .confirm(s):
            return L10n.format("executor.activity.confirm", s.truncatedForDisplay(60))
        case .done:
            return L10n.tr("executor.activity.done")
        }
    }
}

/// What an intent would do if it ran, whichever way it arrives: a model command (`Action.effectKind`), a local or
/// instant command, voice, text or an integration. Callers that cannot tell must say `.unknown`.
public enum EffectKind: Equatable, Sendable {
    /// Stop, pause, mute, clearing drawings, help, manual settings, waiting, ending the task.
    case control
    /// Reading the screen and showing an instruction: `say`, a drawing, `look`. Exclusion checks still apply.
    case guidance
    /// Anything that changes the Mac or leaves it: pointer, click, keys, typing, scrolling, opening an app or URL,
    /// saving a note, the clipboard, an integration call, and asking to approve one of these.
    case effect
    case unknown
}

/// The answer of `EffectKind.decision`. Asked right before the effect, also after any wait.
public enum EffectDecision: Equatable, Sendable {
    case allow
    /// Allowed only once the consents and the target pass their own checks (exclusions, `RiskGate`, approvals).
    case allowAfterChecks
    /// Refused: end the attempt. Nothing runs in its place.
    case block

    public var isBlocked: Bool { self == .block }
}

public extension EffectKind {
    /// The single decision every path consults before an effect.
    /// Control and guidance are allowed, effects require their own checks (exclusions, `RiskGate`, approvals),
    /// and unknown effects are always blocked.
    var decision: EffectDecision {
        switch self {
        case .control, .guidance: return .allow
        case .effect: return .allowAfterChecks
        case .unknown: return .block
        }
    }
}

public extension Target {
    var shortDescription: String {
        switch self {
        case let .element(id): return "#\(id)"
        case let .point(p): return "\(Int(p.x.rounded())),\(Int(p.y.rounded()))"
        }
    }
}

public extension String {
    func truncatedForDisplay(_ max: Int) -> String {
        let flat = replacingOccurrences(of: "\n", with: " ⏎ ")
        guard flat.count > max else { return flat }
        return String(flat.prefix(max - 1)) + "…"
    }
}
