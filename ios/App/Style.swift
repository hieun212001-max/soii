import SwiftUI
import UIKit

extension Color {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            let v = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let ink = pair(0x13262b, 0xe8f0f1)
    static let soft = pair(0x4b6066, 0xa3b6bb)
    static let face = pair(0xfbfcfc, 0x1b2a2f)
    static let sunk = pair(0xedf2f3, 0x243640)
    static let main = pair(0x0b6169, 0x6fd0d6)
    static let onMain = pair(0xffffff, 0x06282c)
    static let live = pair(0xc22f3d, 0xff8a90)
    static let warn = pair(0x8a5300, 0xf3c26b)
    static let warnBack = pair(0xfdf0d8, 0x3a3020)
}

struct MainButton: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ButtonFace(quiet: quiet, enabled: enabled)).opacity(configuration.isPressed ? 0.75 : 1)
    }
}
struct ButtonFace: ViewModifier {
    var quiet = false
    var enabled = true
    func body(content: Content) -> some View {
        content
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundColor(!enabled ? .soft : quiet ? .live : .onMain)
            .background(RoundedRectangle(cornerRadius: 14).fill(!enabled || quiet ? Color.sunk : Color.main))
    }
}

struct Heading: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title.bold()).foregroundColor(.ink).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
    }
}

struct Note: View {
    var title: String
    var text: String
    var warning = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if warning { Image(systemName: "exclamationmark.triangle").foregroundColor(.warn).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.ink)
                Text(text).font(.subheadline).foregroundColor(warning ? .ink : .soft)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(warning ? Color.warnBack : Color.sunk))
        .accessibilityElement(children: .combine)
    }
}

struct Message: View {
    var text: String?
    var body: some View {
        if let text {
            Text(text).font(.subheadline).foregroundColor(.live).fixedSize(horizontal: false, vertical: true)
        }
    }
}
