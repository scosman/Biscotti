import SwiftUI

/// A solid live dot with two rings rippling out of it: the RECORDING badge's
/// dot (red, 11 pt) and the healthy track chips' dot (sage, 7 pt).
///
/// The ripple rings are hidden under Reduce Motion, leaving a static dot.
/// Decorative: hidden from accessibility (the surrounding label says it).
struct RecordingPulseDot: View {
    let color: Color
    let diameter: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rippleActive = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                ForEach(0 ..< 2, id: \.self) { index in
                    Circle()
                        .stroke(color, lineWidth: 1)
                        .frame(width: diameter, height: diameter)
                        .scaleEffect(rippleActive ? 2.6 : 0.6)
                        .opacity(rippleActive ? 0 : 0.4)
                        .animation(
                            .easeOut(duration: 2.0)
                                .repeatForever(autoreverses: false)
                                .delay(Double(index) * 1.0),
                            value: rippleActive
                        )
                }
            }

            Circle()
                .fill(color)
                .frame(width: diameter, height: diameter)
        }
        .onAppear { rippleActive = true }
        .accessibilityHidden(true)
    }
}
