import AppKit
import SkyfallCore
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// Skyfall's cursor: how it looks (Settings › Cursor), what it says, and the
// view that draws it on the click-through overlay and in Settings.
// ---------------------------------------------------------------------------

// MARK: - Look

enum CursorStyle: String, CaseIterable {
    case tag, ring, glow

    var title: String {
        switch self {
        case .tag: return "Tag"
        case .ring: return "Ring"
        case .glow: return "Glow"
        }
    }

    var detail: String {
        switch self {
        case .tag: return "Says what it’s doing"
        case .ring: return "Circles the target"
        case .glow: return "A soft highlight"
        }
    }
}

enum CursorTint: String, CaseIterable {
    case accent, blue, purple, pink, orange, green, graphite

    var title: String {
        self == .accent ? "System accent" : rawValue.capitalized
    }

    var nsColor: NSColor {
        switch self {
        case .accent: return .controlAccentColor
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .graphite: return .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// Black or white, whichever reads better on the tint: the accent color
    /// can be yellow.
    var ink: Color { Self.prefersBlackInk(on: nsColor) ? .black : .white }

    static func prefersBlackInk(on color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        // Not the exact contrast tie (0.18): white on blue is what macOS does.
        return luminance > 0.36
    }

    /// The dot beside the name in the menu, which drops SwiftUI shapes.
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.nsColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

struct CursorLook: Equatable {
    static let sizes: ClosedRange<Double> = 0.75...1.75

    var style: CursorStyle = .tag
    var tint: CursorTint = .accent
    var size: Double = 1
    /// Move from one target to the next instead of appearing there.
    var glides = true

    private static let styleKey = "skyfall.cursorStyle"
    private static let tintKey = "skyfall.cursorColor"
    private static let sizeKey = "skyfall.cursorSize"
    private static let glidesKey = "skyfall.cursorGlides"

    static func load(from defaults: UserDefaults = .standard) -> CursorLook {
        var look = CursorLook()
        look.style = defaults.string(forKey: styleKey).flatMap(CursorStyle.init) ?? look.style
        look.tint = defaults.string(forKey: tintKey).flatMap(CursorTint.init) ?? look.tint
        if let size = defaults.object(forKey: sizeKey) as? Double {
            look.size = min(max(size, sizes.lowerBound), sizes.upperBound)
        }
        look.glides = defaults.object(forKey: glidesKey) as? Bool ?? look.glides
        return look
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(style.rawValue, forKey: Self.styleKey)
        defaults.set(tint.rawValue, forKey: Self.tintKey)
        defaults.set(size, forKey: Self.sizeKey)
        defaults.set(glides, forKey: Self.glidesKey)
    }
}

// MARK: - Words

/// What the cursor says about an action.
struct CursorWords: Equatable {
    /// The Tag style's words.
    var tag: String
    /// The chip beside Ring and Glow; nil once the action is under way.
    var chip: String?
    /// The arrow for a scroll.
    var symbol: String?
    /// Pointing something out, not acting on it.
    var pointsOut = false

    init(tag: String, chip: String? = nil, symbol: String? = nil, pointsOut: Bool = false) {
        self.tag = tag
        self.chip = chip
        self.symbol = symbol
        self.pointsOut = pointsOut
    }

    init(action: ProposedAction, phase: ActionPhase) {
        let name = [action.label, action.visionTarget].compactMap { $0 }.first { !$0.isEmpty }
        func words(_ proposed: String, _ performing: String, _ performed: String) -> String {
            switch phase {
            case .proposed: return proposed
            case .performing: return performing
            case .performed: return performed
            }
        }
        switch action.kind {
        case .click:
            tag = words(name.map { "Click \($0)" } ?? "Click", "Clicking", "Clicked")
        case .type:
            tag = words("Type “\(action.text ?? "")”", "Typing", "Typed")
        case .scroll:
            let way = action.direction?.rawValue ?? ""
            tag = words("Scroll \(way)", "Scrolling \(way)", "Scrolled \(way)")
            symbol = action.direction == .up ? "arrow.up" : "arrow.down"
        case .drag:
            tag = words("Draw", "Drawing", "Drawn")
        case .point, .highlight:
            tag = name ?? "Look here"
            pointsOut = true
        default:
            tag = name ?? ""
        }
        // A click's chip is the bare name, as the ring always had it.
        if phase == .proposed || pointsOut { chip = action.kind == .click ? name : tag }
    }
}

// MARK: - Drawing

/// The arrow, its tip at the origin of its frame.
struct CursorArrow: Shape {
    static let size = CGSize(width: 20, height: 27)

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 25.5))
        path.addQuadCurve(to: CGPoint(x: 2, y: 26.3), control: CGPoint(x: 0, y: 28))
        path.addLine(to: CGPoint(x: 7.6, y: 21))
        path.addLine(to: CGPoint(x: 18.5, y: 21))
        path.addQuadCurve(to: CGPoint(x: 19.4, y: 19), control: CGPoint(x: 21.4, y: 21))
        path.addLine(to: .zero)
        path.closeSubpath()
        return path.applying(CGAffineTransform(
            scaleX: rect.width / Self.size.width, y: rect.height / Self.size.height))
    }
}

/// The cursor at `point` of a canvas. One view for every action, so it can
/// glide from one target to the next.
struct AgentCursorView: View {
    let look: CursorLook
    let point: CGPoint
    let canvas: CGSize
    let words: CursorWords
    /// False for the pictures in the style list.
    var drawsText = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The widest words; longer ones are cut in the middle.
    static let maxTextWidth: CGFloat = 220

    /// Words go to the left of the target, or above it, near a screen edge.
    static func flips(point: CGPoint, canvas: CGSize, size: Double) -> (x: Bool, y: Bool) {
        (point.x + (maxTextWidth + 60) * size > canvas.width && point.x > canvas.width / 2,
         point.y + 60 * size > canvas.height && point.y > canvas.height / 2)
    }

    var body: some View {
        ZStack {
            mark
            if drawsText { text }
        }
        .frame(width: 0, height: 0)
        .position(point)
        .animation(look.glides && !reduceMotion ? .easeInOut(duration: 0.2) : nil, value: point)
        .allowsHitTesting(false)
    }

    // Everything below is laid out around the target, the zero-size frame.

    @ViewBuilder
    private var mark: some View {
        let size = look.size
        switch look.style {
        case .tag:
            if words.pointsOut {
                Circle()
                    .strokeBorder(look.tint.color, style: StrokeStyle(lineWidth: 2.5 * size, dash: [6 * size, 4 * size]))
                    .frame(width: 44 * size, height: 44 * size)
                    .fixedSize()
            }
            arrow(fill: look.tint.color, line: .white)
        case .ring:
            Circle()
                .strokeBorder(look.tint.color, style: StrokeStyle(
                    lineWidth: 3 * size, dash: words.pointsOut ? [6 * size, 4 * size] : []))
                .background(Circle().fill(look.tint.color.opacity(0.12)))
                .frame(width: 52 * size, height: 52 * size)
                .fixedSize()
            if let symbol = words.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 20 * size, weight: .semibold))
                    .foregroundStyle(look.tint.color)
                    .fixedSize()
            } else if !words.pointsOut {
                Circle().fill(look.tint.color)
                    .frame(width: 6 * size, height: 6 * size)
                    .fixedSize()
            }
        case .glow:
            Circle()
                .fill(RadialGradient(
                    colors: [look.tint.color.opacity(0.75), look.tint.color.opacity(0)],
                    center: .center, startRadius: 0, endRadius: 36 * size))
                .frame(width: 72 * size, height: 72 * size)
                .fixedSize()
            arrow(fill: .white, line: look.tint.color)
        }
    }

    private func arrow(fill: Color, line: Color) -> some View {
        let width = CursorArrow.size.width * look.size
        let height = CursorArrow.size.height * look.size
        return CursorArrow()
            .fill(fill)
            .overlay(CursorArrow().stroke(line, style: StrokeStyle(lineWidth: 1.8 * look.size, lineJoin: .round)))
            .frame(width: width, height: height)
            .fixedSize()
            .shadow(color: .black.opacity(0.35), radius: 2.5, y: 1.5)
            .offset(x: width / 2, y: height / 2)
    }

    @ViewBuilder
    private var text: some View {
        let flip = Self.flips(point: point, canvas: canvas, size: look.size)
        let corner = Alignment(horizontal: flip.x ? .trailing : .leading, vertical: flip.y ? .bottom : .top)
        // The gap to the target: the tag tucks under the arrow, a chip
        // stands clear of the ring.
        let gap: CGSize = look.style == .tag
            ? CGSize(width: flip.x ? 8 : 17, height: flip.y ? 8 : 25)
            : CGSize(width: 32, height: -12)
        let x = (flip.x ? -gap.width : gap.width) * look.size
        let y = (flip.y && look.style == .tag ? -gap.height : gap.height) * look.size
        Group {
            if look.style == .tag {
                HStack(spacing: 4 * look.size) {
                    if let symbol = words.symbol { Image(systemName: symbol) }
                    Text(words.tag).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12 * look.size, weight: .semibold))
                .foregroundStyle(look.tint.ink)
                .padding(.horizontal, 10 * look.size)
                .padding(.vertical, 4 * look.size)
                .background(Capsule().fill(look.tint.color))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
            } else if let chip = words.chip {
                LabelChipView(text: chip).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(
            width: Self.maxTextWidth * look.size, height: 80 * look.size,
            alignment: look.style == .tag ? corner : Alignment(horizontal: corner.horizontal, vertical: .top)
        )
        .fixedSize()
        // From centred on the target to hanging off it by a corner.
        .offset(
            x: (flip.x ? -1 : 1) * Self.maxTextWidth * look.size / 2 + x,
            y: (flip.y && look.style == .tag ? -1 : 1) * 40 * look.size + y
        )
    }
}

// MARK: - Settings

/// The Cursor tab.
struct CursorSections: View {
    @Binding var look: CursorLook
    @State private var yakaEffects = YakaEffects.isOn()

    var body: some View {
        Section {
            HStack(spacing: 12) {
                VStack(spacing: 2) {
                    ForEach(CursorStyle.allCases, id: \.self, content: styleRow)
                }
                .frame(width: 186)
                CursorPreview(look: look)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 196)
        }
        Section("While Yondu works") {
            HStack(spacing: 0) {
                CursorTile(look: look, words: CursorWords(tag: "Clicking")) {
                    RoundedRectangle(cornerRadius: 5).fill(.quaternary).frame(width: 54, height: 20)
                }
                Divider()
                CursorTile(look: look, words: CursorWords(tag: "Typing")) {
                    Text("Finan")
                        .font(.system(size: 11))
                        .frame(width: 66, height: 18, alignment: .leading)
                        .padding(.leading, 6)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.tertiary))
                }
                Divider()
                CursorTile(look: look, words: CursorWords(tag: "Scrolling", symbol: "arrow.down")) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach([46, 34, 42], id: \.self) { width in
                            Capsule().fill(.quaternary).frame(width: width, height: 4)
                        }
                    }
                }
                Divider()
                CursorTile(look: look, words: CursorWords(tag: "Look here", pointsOut: true)) { EmptyView() }
            }
            .frame(height: 72)
            .accessibilityElement()
            .accessibilityLabel("The cursor while clicking, typing, scrolling and pointing something out")
        }
        Section {
            Toggle(isOn: $yakaEffects) {
                Text("Arrow & whistle effects")
                Text("Yondu's red arrow flies to what it acts on, with a short whistle.")
            }
            .onChange(of: yakaEffects) { _, on in
                UserDefaults.standard.set(on, forKey: YakaEffects.key)
            }
        }
        Section {
            Picker("Color", selection: $look.tint) {
                ForEach(CursorTint.allCases, id: \.self) { tint in
                    Label { Text(tint.title) } icon: { Image(nsImage: tint.swatch) }
                        .labelStyle(.titleAndIcon)
                        .tag(tint)
                }
            }
            LabeledContent("Size") {
                Slider(value: $look.size, in: CursorLook.sizes, step: 0.25) {
                    Text("Size")
                } minimumValueLabel: {
                    Text("Small").font(.caption)
                } maximumValueLabel: {
                    Text("Large").font(.caption)
                }
                .labelsHidden()
                .foregroundStyle(.secondary)
                .frame(width: 240)
            }
            Toggle(isOn: $look.glides) {
                Text("Glide between targets")
                Text("Off while Reduce Motion is on in System Settings.")
            }
        }
    }

    private func styleRow(_ style: CursorStyle) -> some View {
        let selected = look.style == style
        var icon = look
        icon.style = style
        icon.size = 0.75
        return Button {
            look.style = style
        } label: {
            HStack(spacing: 10) {
                CursorIcon(look: icon).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(style.title).fontWeight(selected ? .semibold : .regular)
                    Text(style.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(selected ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(style.title), \(style.detail)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A style's picture in the list: the tag without its words.
private struct CursorIcon: View {
    let look: CursorLook

    var body: some View {
        GeometryReader { geo in
            let middle = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let tip = look.style == .ring ? middle : look.style == .glow ? CGPoint(x: 17, y: 14) : CGPoint(x: 13, y: 8)
            if look.style == .tag {
                Capsule().fill(look.tint.color)
                    .frame(width: 20, height: 9)
                    .position(x: 28, y: 31)
            }
            AgentCursorView(look: look, point: tip, canvas: CGSize(width: 1000, height: 1000), words: CursorWords(tag: ""), drawsText: false)
        }
    }
}

/// One small scene of the strip, with the cursor over it.
private struct CursorTile<Scene: View>: View {
    let look: CursorLook
    let words: CursorWords
    @ViewBuilder let scene: Scene

    var body: some View {
        var small = look
        small.size = 0.75
        return ZStack(alignment: .topLeading) {
            scene.frame(maxWidth: .infinity).frame(height: 36).offset(x: -18)
            AgentCursorView(
                look: small, point: CGPoint(x: 32, y: 20), canvas: CGSize(width: 1000, height: 1000), words: words
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A window under the cursor, half in Light and half in Dark: the cursor has
/// to read on both.
private struct CursorPreview: View {
    let look: CursorLook

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                scene(dark: false)
                scene(dark: true)
                    .mask(alignment: .trailing) { Rectangle().frame(width: geo.size.width / 2) }
                AgentCursorView(
                    look: look, point: CGPoint(x: geo.size.width / 2 - 14, y: 108),
                    canvas: CGSize(width: 1000, height: 1000), words: CursorWords(tag: "Clicking")
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .accessibilityElement()
        .accessibilityLabel("Preview of the cursor clicking a button")
    }

    private func scene(dark: Bool) -> some View {
        let line = Color(white: dark ? 0.3 : 0.87)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 8, height: 8) }
                Spacer()
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Color(white: dark ? 0.23 : 0.93))
            ForEach([120, 146], id: \.self) { width in
                Capsule().fill(line).frame(width: width, height: 6).padding(.leading, 14)
            }
            Text("New Folder")
                .font(.system(size: 12))
                .foregroundStyle(dark ? .white : .black)
                .frame(width: 100, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(line))
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .background(Color(white: dark ? 0.16 : 1))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9))
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .background(dark ? Color(red: 0.09, green: 0.13, blue: 0.23) : Color(red: 0.73, green: 0.82, blue: 0.95))
    }
}
