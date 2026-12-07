import SwiftUI

enum MobileInk {
    static let paper = Color(red: 0.969, green: 0.965, blue: 0.936)
    static let card = Color(red: 1, green: 1, blue: 0.982)
    static let ink = Color(red: 0.063, green: 0.166, blue: 0.142)
    static let evergreen = Color(red: 0.044, green: 0.241, blue: 0.198)
    static let dark = Color(red: 0.035, green: 0.175, blue: 0.145)
    static let mint = Color(red: 0.771, green: 0.951, blue: 0.719)
    static let cool = Color(red: 0.863, green: 0.911, blue: 0.850)
    static let muted = Color(red: 0.31, green: 0.375, blue: 0.326)
    static let rule = Color(red: 0.837, green: 0.85, blue: 0.796)
}

struct MobileWave: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height, baseline = h * 0.52
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: baseline))
            axis.addLine(to: CGPoint(x: w, y: baseline))
            context.stroke(axis, with: .color(MobileInk.mint.opacity(0.24)), style: .init(lineWidth: 1, dash: [1, 4]))
            // A family of phase-shifted curves gives the voice trace its ribbon-like depth.
            for strand in 0..<29 {
                let mix = Double(strand) / 28
                var wave = Path()
                for step in 0...180 {
                    let x = Double(step) / 180
                    let envelope = 0.22 * exp(-pow((x - 0.18) * 8, 2))
                        + 0.47 * exp(-pow((x - 0.43) * 8, 2))
                        + 0.72 * exp(-pow((x - 0.69) * 8, 2))
                        + 0.23 * exp(-pow((x - 0.83) * 12, 2))
                    let a = sin(x * 34 - mix * 3.5)
                    let b = sin(x * 19 + mix * 4)
                    let y = baseline + (a * 0.67 + b * 0.33) * h * 0.61 * envelope
                    let point = CGPoint(x: w * x, y: y)
                    if step == 0 { wave.move(to: point) } else { wave.addLine(to: point) }
                }
                context.stroke(wave, with: .color(MobileInk.mint.opacity(0.2 + (1 - mix) * 0.52)), lineWidth: 0.8)
            }
        }
        .accessibilityHidden(true)
    }
}

struct MobileBrand: View {
    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(MobileInk.evergreen)
                Image(systemName: "waveform").font(.system(size: 18, weight: .bold)).foregroundStyle(MobileInk.mint)
            }.frame(width: 35, height: 35)
            Text("SideCue").font(.system(size: 24, weight: .bold, design: .rounded)).tracking(-1.3)
            Rectangle().fill(MobileInk.rule).frame(width: 1, height: 17)
            Text("言伴").font(.subheadline.weight(.semibold)).foregroundStyle(MobileInk.muted)
        }
        .foregroundStyle(MobileInk.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SideCue 言伴")
    }
}

struct MobileIconButton: View {
    let icon: String
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(MobileInk.ink).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.accessibilityLabel(label).accessibilityIdentifier(id)
    }
}

struct MobileNotice: View {
    let message: String
    var body: some View {
        if !message.isEmpty {
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "info.circle") }
                .font(.footnote).foregroundStyle(MobileInk.ink)
                .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileInk.cool, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct MobileSpeakerPicker: View {
    let selected: Speaker
    let prefix: String
    let select: (Speaker) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach([Speaker.other, .me], id: \.self) { speaker in
                Button { select(speaker) } label: {
                    Label(speaker == .me ? "我" : "对方", systemImage: speaker == .me ? "person.fill" : "person")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected == speaker ? MobileInk.ink : MobileInk.muted)
                        .frame(maxWidth: .infinity).frame(minHeight: 39)
                        .background(selected == speaker ? MobileInk.card : .clear, in: RoundedRectangle(cornerRadius: 9))
                }.accessibilityAddTraits(selected == speaker ? .isSelected : [])
                    .accessibilityIdentifier(prefix + (speaker == .me ? ".me" : ".other"))
            }
        }.padding(3).background(MobileInk.cool.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct MobilePrimary: ButtonStyle {
    var light = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity).frame(minHeight: 50)
            .foregroundStyle(light ? MobileInk.ink : Color.white)
            .background(light ? MobileInk.mint : MobileInk.evergreen, in: RoundedRectangle(cornerRadius: 15))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
