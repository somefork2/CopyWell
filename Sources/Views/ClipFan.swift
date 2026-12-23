import SwiftUI

/// The app in one picture: the things people copy, flying in from every side
/// and settling into one hand of cards.
///
/// It opens the setup guide and the subscription screen. After the landing the
/// front card moves to the back every couple of seconds — the clipboard as it
/// is with CopyWell, where the next copy does not push out the last one.
///
/// Drawn from shapes and system symbols, with no words to translate.
struct ClipFan: View {
    var scale: CGFloat = 1

    @State private var landed = false
    @State private var order = Array(0..<Card.allCases.count)

    private struct Slot { let x, y, angle, size: CGFloat }
    private static let slots = [
        Slot(x: 0, y: 0, angle: 0, size: 1),
        Slot(x: -104, y: 12, angle: -8, size: 0.88),
        Slot(x: 104, y: 12, angle: 8, size: 0.88),
        Slot(x: -186, y: 34, angle: -15, size: 0.74),
        Slot(x: 186, y: 34, angle: 15, size: 0.74),
    ]
    /// Where each card comes from, before it lands.
    private static let origins: [CGSize] = [
        CGSize(width: 0, height: -260), CGSize(width: -420, height: -120), CGSize(width: 420, height: -140),
        CGSize(width: -400, height: 200), CGSize(width: 400, height: 220),
    ]

    var body: some View {
        ZStack {
            Ellipse()
                .fill(Theme.accent.opacity(landed ? 0.32 : 0))
                .frame(width: 380, height: 120)
                .blur(radius: 60)
                .offset(y: 30)

            ForEach(Card.allCases, id: \.self) { card in
                let place = order.firstIndex(of: card.rawValue) ?? 0
                let slot = Self.slots[place]
                let origin = Self.origins[card.rawValue]
                CardFace(card: card)
                    .scaleEffect(slot.size)
                    .rotationEffect(.degrees(landed ? slot.angle : slot.angle * 4))
                    .offset(x: landed ? slot.x : origin.width, y: landed ? slot.y : origin.height)
                    .opacity(landed ? 1 : 0)
                    .zIndex(Double(Self.slots.count - place))
                    .animation(landing(place), value: landed)
            }
        }
        .frame(width: 560, height: 190)
        .scaleEffect(scale)
        .frame(width: 560 * scale, height: 190 * scale)
        .accessibilityHidden(true)
        .onAppear { landed = true }
        .task {
            guard !Motion.isReduced else { return }
            try? await Task.sleep(for: .seconds(2.6))
            while !Task.isCancelled {
                withAnimation(.spring(response: 0.7, dampingFraction: 0.78)) {
                    order.append(order.removeFirst())
                }
                try? await Task.sleep(for: .seconds(2.2))
            }
        }
    }

    private func landing(_ place: Int) -> Animation {
        guard !Motion.isReduced else { return .easeOut(duration: 0.3) }
        // The far cards first, the front one last, on top.
        return .spring(response: 0.75, dampingFraction: 0.72)
            .delay(Double(Self.slots.count - 1 - place) * 0.11 + 0.1)
    }

    private enum Card: Int, CaseIterable { case picture, text, link, color, code }

    private struct CardFace: View {
        let card: Card

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            face
                .frame(width: 148, height: 104)
                .background(Theme.elevated)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Theme.separator, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        }

        @ViewBuilder
        private var face: some View {
            switch card {
            case .picture:
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [Color(hex: "F7B267"), Color(hex: "F4845F"), Color(hex: "7B5EA7")],
                                   startPoint: .top, endPoint: .bottom)
                    Circle().fill(.white.opacity(0.85)).frame(width: 26).offset(x: 28, y: -50)
                    Hills(peaks: [0.55, 0.2, 0.6, 0.35]).fill(Color(hex: "4A3F6B")).frame(height: 52)
                    Hills(peaks: [0.7, 0.5, 0.25, 0.6]).fill(Color(hex: "2E2A4A")).frame(height: 36)
                }
            case .text:
                VStack(alignment: .leading, spacing: 8) {
                    symbol("text.quote")
                    ForEach([96, 108, 64], id: \.self) { width in
                        Capsule().fill(Color.primary.opacity(0.16)).frame(width: width, height: 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            case .link:
                VStack(alignment: .leading, spacing: 12) {
                    symbol("link")
                    Text(verbatim: "apple.com")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            case .color:
                VStack(spacing: 0) {
                    Color(hex: "2F9E8F")
                    Text(verbatim: "#2F9E8F")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .frame(height: 30)
                }
            case .code:
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "func copy() {").foregroundStyle(.primary)
                    Text(verbatim: "  keep(it)").foregroundStyle(Theme.accent)
                    Text(verbatim: "}").foregroundStyle(.primary)
                }
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .environment(\.layoutDirection, .leftToRight)
            }
        }

        private func symbol(_ name: String) -> some View {
            Image(systemName: name)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.accent)
        }
    }

    /// A row of rounded hills, for the picture card.
    private struct Hills: Shape {
        let peaks: [CGFloat]

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * peaks[0]))
            let step = rect.width / CGFloat(peaks.count - 1)
            for index in 1..<peaks.count {
                let from = CGPoint(x: rect.minX + step * CGFloat(index - 1), y: rect.minY + rect.height * peaks[index - 1])
                let to = CGPoint(x: rect.minX + step * CGFloat(index), y: rect.minY + rect.height * peaks[index])
                path.addCurve(to: to, control1: CGPoint(x: from.x + step / 2, y: from.y),
                              control2: CGPoint(x: to.x - step / 2, y: to.y))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}
