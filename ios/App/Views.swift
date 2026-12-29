import SwiftUI
import UIKit

// Bước 1
struct PickView: View {
    @EnvironmentObject private var model: AppModel
    @State private var askAddress = false
    @State private var address = ""
    @State private var badAddress = false
    @State private var askName = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Heading("Chọn máy tính")
            Label(model.hasWiFi ? "Đang tìm trong mạng WiFi này" : "iPhone chưa kết nối WiFi", systemImage: model.hasWiFi ? "wifi" : "wifi.slash")
                .font(.subheadline).foregroundColor(.soft)
            Message(text: model.message)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.computers) { pc in
                        if pc.id != model.computers.first?.id { Divider() }
                        row(pc)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.sunk))
                if model.computers.isEmpty {
                    Note(title: "Chưa thấy máy tính nào", text: "Mở Soi trên máy tính Windows. Hai máy phải ở cùng một mạng.")
                }
            }
            Button("Nhập địa chỉ máy tính") { badAddress = false; askAddress = true }
                .frame(maxWidth: .infinity, minHeight: 44)
            Button("Tên hiện trên máy tính: \(model.name)") { newName = model.name; askName = true }
                .font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
        }
        .alert("Địa chỉ máy tính", isPresented: $askAddress) {
            TextField("192.168.1.10", text: $address).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
            Button("Hủy", role: .cancel) {}
            Button("Kết nối") { badAddress = !model.choose(address: address) }
        } message: {
            Text("Trên máy tính, chọn Kết nối bằng địa chỉ để xem.")
        }
        .alert("Địa chỉ không đúng", isPresented: $badAddress) {
            Button("Nhập lại") { askAddress = true }
        } message: {
            Text("Địa chỉ gồm bốn số cách nhau bằng dấu chấm, ví dụ 192.168.1.10.")
        }
        .alert("Tên hiện trên máy tính", isPresented: $askName) {
            TextField("iPhone của Lan", text: $newName)
            Button("Hủy", role: .cancel) {}
            Button("Lưu") { model.rename(newName) }
        }
    }

    private func row(_ pc: FoundPC) -> some View {
        Button { model.choose(pc) } label: {
            HStack(spacing: 11) {
                Image(systemName: "desktopcomputer").foregroundColor(.main).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pc.name).font(.body.weight(.semibold)).foregroundColor(.ink)
                    Text(pc.network.isEmpty ? "Sẵn sàng" : "Sẵn sàng, mạng \(pc.network)").font(.footnote).foregroundColor(.soft)
                }
                Spacer()
                if model.connectingID == pc.id { ProgressView() }
                else { Image(systemName: "chevron.right").font(.footnote).foregroundColor(.soft).accessibilityHidden(true) }
            }
            .padding(.horizontal, 12).frame(minHeight: 62).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.connectingID != nil)
    }
}

// Bước 2
struct CodeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("Quay lại") { model.leave() }.frame(minHeight: 44)
            Heading("Nhập mã")
            Text("Mã đang hiện trên màn hình máy tính.").foregroundColor(.soft)
            ZStack {
                TextField("Mã 6 số", text: $code)
                    .keyboardType(.numberPad).focused($focused)
                    .foregroundColor(.clear).tint(.clear).frame(height: 52)
                digits.allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            Message(text: model.message)
            Spacer()
            Button(model.waitingForPC ? "Đang ghép nối" : "Ghép nối") { model.submit(code: code) }
                .buttonStyle(MainButton())
                .disabled(code.count < Handshake.digits || model.waitingForPC)
        }
        .onAppear { focused = true }
        .onChange(of: code) { new in
            let clean = String(new.filter { $0.isASCII && $0.isNumber }.prefix(Handshake.digits))
            if clean != new { code = clean }
        }
        .onChange(of: model.message) { new in if new != nil { code = ""; focused = true } }
    }

    private var digits: some View {
        let typed = Array(code)
        return HStack(spacing: 6) {
            ForEach(0 ..< Handshake.digits, id: \.self) { i in
                Text(i < typed.count ? String(typed[i]) : " ")
                    .font(.title2.weight(.semibold).monospacedDigit()).foregroundColor(.ink)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.sunk))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.main, lineWidth: i == typed.count && focused ? 2 : 0))
            }
        }
    }
}

// Bước 3, và trạng thái đang chiếu / mất kết nối (bước 4, 5)
struct ReadyView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isBroadcasting, let status = model.broadcast {
                switch status.state {
                case .lost: lost(status)
                case .live: live
                default: Heading("Đang kết nối"); Text(model.current?.name ?? "").foregroundColor(.soft)
                }
                Spacer()
                Button("Dừng chiếu") { model.stopBroadcast() }.buttonStyle(MainButton(quiet: true))
            } else {
                Button("Máy tính khác") { model.leave() }.frame(minHeight: 44)
                Heading(model.current?.name ?? "")
                Text("Đã ghép nối").foregroundColor(.soft)
                Note(title: "Mọi thứ trên màn hình sẽ hiện ở máy tính", text: "Gồm cả thông báo và tin nhắn. Bạn có thể bật chế độ Tập trung trước.")
                Spacer()
                Text("Sau khi bấm, iOS sẽ mở bảng xác nhận.").font(.footnote).foregroundColor(.soft).frame(maxWidth: .infinity)
                BroadcastButton(title: "Bắt đầu chiếu").frame(height: 50)
            }
        }
    }

    @ViewBuilder private var live: some View {
        Heading("Đang chiếu")
        Text("Màn hình iPhone đang hiện trên \(model.current?.name ?? "máy tính"). Bạn có thể rời Soi và dùng iPhone như thường.").foregroundColor(.soft)
    }

    @ViewBuilder private func lost(_ status: BroadcastStatus) -> some View {
        let network = model.current?.network ?? ""
        Heading("Đang kết nối lại")
        if status.reason == .wifi {
            Note(title: network.isEmpty ? "iPhone không còn ở WiFi" : "iPhone không còn ở \(network)", text: "Kết nối lại mạng này để tiếp tục chiếu.", warning: true)
        } else {
            Note(title: "Mất kết nối với \(model.current?.name ?? "máy tính")",
                 text: network.isEmpty ? "Kiểm tra máy tính còn mở Soi và hai máy cùng mạng." : "Kiểm tra máy tính còn mở Soi và iPhone còn ở mạng \(network).", warning: true)
        }
    }
}

// Bước 6
struct PermissionView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Heading("Soi chưa tìm được máy tính")
            Note(title: "Quyền Mạng cục bộ đang tắt", text: "Soi cần quyền này để thấy máy tính trong cùng WiFi.", warning: true)
            VStack(alignment: .leading, spacing: 10) {
                Text("1. Mở Cài đặt")
                Text("2. Bật Mạng cục bộ")
                Text("3. Quay lại Soi")
            }
            .foregroundColor(.ink).padding(.top, 8)
            Spacer()
            Button("Mở Cài đặt") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(MainButton())
        }
    }
}
