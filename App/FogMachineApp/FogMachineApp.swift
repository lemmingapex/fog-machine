import SwiftUI

@main
struct FogMachineApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
            Window("Fog Machine", id: "main") {
                ContentView().environment(model).frame(minWidth: 760, minHeight: 520)
                    .task { model.connect() }
            }
            .defaultSize(width: 1100, height: 760)
        #else
            WindowGroup { ContentView().environment(model) }
                .onChange(of: scenePhase, initial: true) {
                    switch scenePhase {
                    case .active: model.connect()
                    // iOS suspends the app soon, which would leave the group waiting for this device.
                    case .background: model.disconnect()
                    default: break
                    }
                }
        #endif
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab.plan
    @State private var invitation: Invitation?

    enum AppTab: Hashable { case plan, search, documents, group }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Plan Sites", systemImage: "antenna.radiowaves.left.and.right", value: AppTab.plan) {
                PlanView()
            }
            Tab("Search Area", systemImage: "figure.walk", value: AppTab.search) { SearchAreaView() }
            Tab("Documents", systemImage: "doc.text.viewfinder", value: AppTab.documents) { DocumentsView() }
            Tab("Group", systemImage: "point.3.connected.trianglepath.dotted", value: AppTab.group) {
                GroupView()
            }
        }
        .onOpenURL { url in
            guard let code = Invitation.code(in: url) else { return }
            if code == model.groupCode {
                invitation = nil
                tab = .group
            } else {
                invitation = Invitation(code: code)
            }
        }
        // Any website or QR code can open such a link, so always ask.
        .alert("Join this group?", isPresented: Binding(presenting: $invitation), presenting: invitation) {
            invitation in
            Button("Join") {
                model.join(invitation.code)
                tab = .group
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if model.groupCode == nil {
                Text("You will share work with everyone in it. Only join groups of people you trust.")
            } else {
                Text(
                    "This device will leave its current group and forget that group's code. You will share work with everyone in the new group. Only join groups of people you trust."
                )
            }
        }
    }
}

extension Binding where Value == Bool {
    /// True while there is something to present. Setting it to false removes that.
    init<Item: Sendable>(presenting item: Binding<Item?>) {
        self.init(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}
