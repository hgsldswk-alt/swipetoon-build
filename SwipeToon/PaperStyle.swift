import SwiftUI

private func adaptiveColor(_ light: UInt, _ dark: UInt) -> Color {
    Color(uiColor: UIColor { traits in
        let rgb = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    })
}

let klein = Color(red: 43 / 255, green: 76 / 255, blue: 155 / 255)
let sun = Color(red: 246 / 255, green: 211 / 255, blue: 101 / 255)
let ink = adaptiveColor(0x2B4C9B, 0xBACFFF)
let paper = adaptiveColor(0xFCF6EC, 0x151A26)
let card = adaptiveColor(0xFFFDF9, 0x232C40)
private let paperEdge = adaptiveColor(0xFFFFFF, 0x394763)
private let paperShadow = adaptiveColor(0x966329, 0x000000)

extension View {
    func paperCard(radius: CGFloat = 18) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape.fill(card)
                .overlay(shape.strokeBorder(paperEdge, lineWidth: 2))
                .shadow(color: paperShadow.opacity(0.15), radius: 10, y: 6)
        }
    }

    func paperButton(primary: Bool = false) -> some View {
        buttonStyle(PaperButtonStyle(primary: primary))
    }
}

private struct PaperButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return configuration.label
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.76)
            .foregroundStyle(primary ? Color.white : ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(primary ? klein : card, in: shape)
            .overlay(shape.strokeBorder(primary ? .white.opacity(0.15) : paperEdge, lineWidth: 1.5))
            .contentShape(shape)
            .shadow(color: paperShadow.opacity(0.13), radius: 6, y: 3)
            .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.46)
    }
}
