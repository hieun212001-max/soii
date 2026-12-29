import SwiftUI

@main
struct SoiApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Color.main)
                .onChange(of: phase) { new in
                    if new == .active { model.becameActive() }
                    if new == .background { model.wentToBackground() }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.screen == .ready { ReadyView() }
            else if model.screen == .code { CodeView() }
            else if model.permissionDenied { PermissionView() }
            else { PickView() }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: 560, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(Color.face.ignoresSafeArea())
    }
}
