import SwiftUI
import WHOOPCore

/// Provisional values are documented, with their provenance, in design/tokens/home.json.
enum PulseColor {
    static func recoveryScore(_ value: Double?) -> Color {
        guard let value else { return muted }
        return value <= 33 ? Color(pulseHex: 0xFF002E) : value <= 66 ? recoveryYellow : readiness
    }
    static let background = Color(pulseHex: 0x101517)
    static let top = Color(pulseHex: 0x263239)
    static let card = Color(pulseHex: 0x2B3135)
    static let elevated = Color(pulseHex: 0x41484C)
    static let text = Color(pulseHex: 0xF4F6F7)
    static let muted = Color(pulseHex: 0x9FA9AF)
    static let sleep = Color(pulseHex: 0x7CA5BB)
    static let readiness = Color(pulseHex: 0x13DF31)
    static let load = Color(pulseHex: 0x009FE7)
    static let mint = Color(pulseHex: 0x00DCA4)
    static let recoveryYellow = Color(pulseHex: 0xFFE000)
    static let yellow = Color(pulseHex: 0xFFAA15)
}
private extension Color {
    init(pulseHex: UInt32) {
        self.init(red: Double((pulseHex >> 16) & 255) / 255,
                  green: Double((pulseHex >> 8) & 255) / 255, blue: Double(pulseHex & 255) / 255)
    }
}
enum PulseFont {
    static func body(_ size: CGFloat = 13) -> Font { AppLanguage.isArabic ? .system(size: size) : .custom("ProximaNova-Regular", size: size, relativeTo: .body) }
    static func label(_ size: CGFloat = 9) -> Font { AppLanguage.isArabic ? .system(size: size, weight: .bold) : .custom("DINPro-Bold", size: size, relativeTo: .caption) }
    static func number(_ size: CGFloat = 31) -> Font { .custom("DINPro-Bold", size: size, relativeTo: .title) }
    static func compact(_ size: CGFloat) -> Font { .custom("DINPro-Medium", size: size, relativeTo: .body) }
    static let section = body(20).weight(.semibold)
}
/// Point geometry from the 945 × 2048 reference at a 393 × 852 viewport.
/// Touch areas can extend beyond the visible shape without enlarging it.
enum ReferenceSize {
    static let pageInset: CGFloat = 14.5
    static let ringDiameter: CGFloat = 81
    static let ringStroke: CGFloat = 5.8
    static let cardRadius: CGFloat = 13
    static let cardPadding: CGFloat = 14
    static let dayStripWidth: CGFloat = 126
    static let dayStripHeight: CGFloat = 28
    static let navigationHeight: CGFloat = 58
    static let avatar: CGFloat = 29
    static let minimumTouch: CGFloat = 44
}
struct PulseCard<Content: View>: View {
    private let content: Content
    var padding: CGFloat
    init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(PulseColor.card, in: RoundedRectangle(cornerRadius: ReferenceSize.cardRadius, style: .continuous))
    }
}
/// The visible circle stays within its declared diameter on Home and detail pages.
/// A missing/zero score draws only the track; no round-cap dot suggests activity.
struct PulseRingTrack: View {
    let fraction: Double
    let tint: Color
    var lineWidth: CGFloat = ReferenceSize.ringStroke
    var marker: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0
    var body: some View {
        ZStack {
            Circle().inset(by: lineWidth / 2).stroke(.white.opacity(0.10), lineWidth: lineWidth)
            Circle().inset(by: lineWidth / 2).trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90)).opacity(progress > 0 ? 1 : 0)
            if let marker, marker.isFinite, (0...1).contains(marker) {
                Circle().inset(by: lineWidth / 2).trim(from: max(0, marker - 0.002), to: min(1, marker + 0.002))
                    .stroke(.white.opacity(0.8), lineWidth: lineWidth).rotationEffect(.degrees(-90))
            }
        }.environment(\.layoutDirection, .leftToRight).accessibilityHidden(true)
            .onAppear(perform: update).onChange(of: fraction) { _, _ in update() }
            .onChange(of: reduceMotion) { _, _ in update() }
    }
    private func update() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.7)) {
            progress = fraction.isFinite ? min(1, max(0, fraction)) : 0
        }
    }
}

struct PulseRing: View {
    let value: String
    let fraction: Double
    let previous: Double?
    let tint: Color
    let label: String
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                ZStack {
                    PulseRingTrack(fraction: fraction, tint: tint, marker: previous)
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(L10n.text(value.hasSuffix("%") ? String(value.dropLast()) : value)).font(PulseFont.number(value == "NO DATA" ? 12 : 26))
                            .contentTransition(.numericText(value: Double(value.replacingOccurrences(of: "%", with: "")) ?? 0))
                        if value.hasSuffix("%") { Text("%").font(PulseFont.number(17)) }
                    }.environment(\.layoutDirection, .leftToRight).tracking(AppLanguage.isArabic ? 0 : -0.8).monospacedDigit().minimumScaleFactor(0.7).padding(9)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.7), value: value)
                }.environment(\.layoutDirection, .leftToRight).aspectRatio(1, contentMode: .fit).frame(maxWidth: ReferenceSize.ringDiameter)
                HStack(spacing: 3) {
                    Text(L10n.text(label)).font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 0.8)
                    Image(systemName: "chevron.forward").font(.system(size: 6, weight: .bold))
                }
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(PulseColor.text)
            .accessibilityLabel(L10n.text("\(label), \(value). View today's context"))
            .accessibilityIdentifier("scoreRing-\(label.lowercased())")
    }
}
struct PulsePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Screenless band outline in the reference header's 24-by-32 coordinate space.
struct TrackerBandSymbol: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 18, y: 2))
        path.addLine(to: CGPoint(x: 10, y: 2))
        path.addCurve(to: CGPoint(x: 4, y: 27), control1: CGPoint(x: 4, y: 6), control2: CGPoint(x: 2, y: 19))
        path.addQuadCurve(to: CGPoint(x: 9, y: 30), control: CGPoint(x: 5, y: 30))
        path.addLine(to: CGPoint(x: 17, y: 30))
        path.addCurve(to: CGPoint(x: 21, y: 17), control1: CGPoint(x: 20, y: 27), control2: CGPoint(x: 21, y: 22))
        path.move(to: CGPoint(x: 18, y: 2))
        path.addCurve(to: CGPoint(x: 14, y: 27), control1: CGPoint(x: 12, y: 9), control2: CGPoint(x: 12, y: 22))
        path.move(to: CGPoint(x: 5, y: 23))
        path.addLine(to: CGPoint(x: 11, y: 23))
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 32)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

struct TrackerStatusIcon: View {
    let connected: Bool
    var offBody = false
    var body: some View {
        TrackerBandSymbol().stroke(.white, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            .frame(width: 23, height: 30)
            .overlay(alignment: .topTrailing) {
                Circle().fill(connected ? (offBody ? PulseColor.yellow : PulseColor.mint) : PulseColor.muted)
                    .frame(width: 6, height: 6).offset(x: 1, y: 3)
            }.accessibilityHidden(true)
    }
}
