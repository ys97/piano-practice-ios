import SwiftUI

// Stand-ins for APIs newer than iOS 16. Where the system has the API, each helper applies exactly the modifier the
// app used before; only older systems get the fallback.

extension View {
    /// `.buttonStyle(.glass)`; before iOS 26, a bordered capsule.
    @ViewBuilder
    func glassButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// `.buttonStyle(.glassProminent)`; before iOS 26, a filled capsule in the tint.
    @ViewBuilder
    func glassProminentButtonStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }

    /// `.glassEffect(.regular, in: shape)`; before iOS 26, the regular material in the same shape.
    @ViewBuilder
    func glassBackground(in shape: some Shape) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// `onChange(of:initial:_:)` with the new value. Before iOS 17, the one-parameter `onChange`, and `initial`
    /// runs the action when the view appears, as iOS 17 does.
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value, initial: initial) { _, new in action(new) }
        } else {
            onChange(of: value, perform: action)
                .onAppear { if initial { action(value) } }
        }
    }

    /// The page's title stays out of the bar: the rail names the page. Before iOS 18, which cannot remove it,
    /// an empty principal item takes its place.
    @ViewBuilder
    func barTitleRemoved() -> some View {
        if #available(iOS 18, *) {
            toolbarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
        } else {
            navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                }
        }
    }
}

extension View {
    /// Hands the view to `f`, so a page can attach its toolbar in a function that picks it by system version.
    func apply<V: View>(@ViewBuilder _ f: (Self) -> V) -> V { f(self) }
}

extension Text {
    /// `foregroundStyle` on a `Text` (iOS 17), for text drawn into a `Canvas`; `foregroundColor` before.
    func tinted(_ color: Color) -> Text {
        if #available(iOS 17, *) {
            foregroundStyle(color)
        } else {
            foregroundColor(color)
        }
    }
}

extension Color {
    /// `mix(with:by:)` (iOS 18, perceptual). Before iOS 18, the same blend computed here in Oklab.
    func blend(with other: Color, by fraction: Double) -> Color {
        if #available(iOS 18, *) {
            return mix(with: other, by: fraction)
        }
        let a = Oklab(self), b = Oklab(other)
        let f = min(1, max(0, fraction))
        return Oklab(l: a.l + (b.l - a.l) * f, a: a.a + (b.a - a.a) * f, b: a.b + (b.b - a.b) * f, alpha: a.alpha + (b.alpha - a.alpha) * f).color
    }
}

/// A colour in Oklab (Björn Ottosson's matrices), from and back to sRGB.
private struct Oklab {
    var l: Double, a: Double, b: Double, alpha: Double

    init(l: Double, a: Double, b: Double, alpha: Double) {
        self.l = l
        self.a = a
        self.b = b
        self.alpha = alpha
    }

    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, al: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &bl, alpha: &al)
        func lin(_ c: CGFloat) -> Double {
            let c = Double(c)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (lr, lg, lb) = (lin(r), lin(g), lin(bl))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        self.l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        alpha = Double(al)
    }

    var color: Color {
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let (l3, m3, s3) = (l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_)
        func srgb(_ c: Double) -> Double {
            let c = min(1, max(0, c))
            return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
        }
        return Color(
            .sRGB,
            red: srgb(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3),
            green: srgb(-1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3),
            blue: srgb(-0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3),
            opacity: alpha,
        )
    }
}
