import ReplayKit
import SwiftUI
import UIKit

/// iOS chỉ cho bắt đầu quay từ nút của hệ thống. Nút đó được phủ trong suốt lên nút của Soi, nên người dùng vẫn bấm trực tiếp vào nó.
struct BroadcastButton: View {
    var title: String
    var body: some View {
        Text(title)
            .modifier(ButtonFace())
            .accessibilityHidden(true)
            .overlay(Picker(title: title))
    }

    private struct Picker: UIViewRepresentable {
        var title: String
        func makeUIView(context: Context) -> PickerView {
            let v = PickerView(frame: CGRect(x: 0, y: 0, width: 300, height: 50))
            v.preferredExtension = Bundle.main.builtInPlugInsURL
                .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?
                .first { $0.pathExtension == "appex" }
                .flatMap { Bundle(url: $0)?.bundleIdentifier }
            v.showsMicrophoneButton = false
            v.title = title
            return v
        }
        func updateUIView(_ view: PickerView, context: Context) { view.title = title }
    }

    final class PickerView: RPSystemBroadcastPickerView {
        var title = "" { didSet { setNeedsLayout() } }
        override func layoutSubviews() {
            super.layoutSubviews()
            for case let button as UIButton in subviews {
                button.frame = bounds
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.accessibilityLabel = title
            }
        }
    }
}
