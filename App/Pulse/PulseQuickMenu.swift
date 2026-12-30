import SwiftUI
import WHOOPCore

/// What the Home plus button offers.
enum PulseQuickAction { case live, journal, strength, activity, session }

struct PulseQuickMenu: View {
    var strengthTitle = "STRENGTH TRAINER"
    let action: (PulseQuickAction) -> Void
    var body: some View {
        VStack(spacing: 0) {
            row("CREATE WHOOP LIVE", "camera", .live)
            row("COMPLETE YOUR JOURNAL", "square.and.pencil", .journal)
            row(strengthTitle, "figure.strengthtraining.traditional", .strength)
            row("ADD ACTIVITY", "plus", .activity)
            row("START ACTIVITY", "stopwatch", .session)
        }.padding(.horizontal, 20).padding(.vertical, 8).frame(width: 255)
            .background(LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.28), Color(red: 0.14, green: 0.16, blue: 0.21)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.07), lineWidth: 0.6))
    }
    private func row(_ title: String, _ symbol: String, _ panel: PulseQuickAction) -> some View {
        Button { action(panel) } label: {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 20, weight: .light)).foregroundStyle(PulseColor.muted).frame(width: 20)
                Text(L10n.text(title)).font(PulseFont.label(10)).tracking(AppLanguage.isArabic ? 0 : 0.9)
                Spacer(minLength: 0)
            }.frame(height: 51).contentShape(Rectangle())
        }.buttonStyle(PulsePressStyle())
    }
}

struct PulsePlanArtwork: View {
    var body: some View {
        ZStack {
            orb("moon.stars.fill", size: 43).offset(x: 10, y: -21)
            orb("heart.fill", size: 28).offset(x: -26, y: -2)
            orb("figure.strengthtraining.traditional", size: 33).offset(x: -8, y: 26)
            orb("shoeprints.fill", size: 25).offset(x: 29, y: 29)
        }.frame(width: 85, height: 98)
    }
    private func orb(_ symbol: String, size: CGFloat) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.08), lineWidth: 2)
            Circle().trim(from: 0.12, to: 0.9).stroke(PulseColor.mint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [13, 4])).rotationEffect(.degrees(-90)).environment(\.layoutDirection, .leftToRight)
            Image(systemName: symbol).font(.system(size: size * 0.40, weight: .light)).foregroundStyle(PulseColor.muted)
        }.frame(width: size, height: size)
    }
}
