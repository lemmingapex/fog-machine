import FogMachine
import FogTerrain
import SwiftUI
import UniformTypeIdentifiers

/// Manages the group, this device, and its elevation data.
struct GroupView: View {
    @Environment(AppModel.self) private var model
    @State private var typedCode = ""
    @State private var isCodeInvalid = false
    @State private var isShowingCode = false
    @State private var isImporting = false
    @State private var tileProblem: String?

    var body: some View {
        NavigationStack {
            Form {
                if let code = model.groupCode { membership(code) } else { joining }
                device
                elevationData
                if !model.log.isEmpty { log }
            }
            .formStyle(.grouped)
            .navigationTitle("Group")
        }
        .task { await model.refreshTiles() }
    }

    // MARK: Group

    @ViewBuilder private var joining: some View {
        Section {
            Button("Create a Group", action: model.createGroup)
        } header: {
            Text("Work together")
        } footer: {
            Text("Devices in a group on the same Wi-Fi network, or near each other, share their work.")
        }
        Section {
            TextField("Group code", text: $typedCode)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.characters)
                #endif
                .onSubmit(join)
            Button("Join Group", action: join).disabled(typedCode.isEmpty)
        } footer: {
            if isCodeInvalid {
                Text("This is not a valid code. Check it for typing mistakes.").foregroundStyle(.red)
            } else {
                Text("Or scan the QR code on another device with the Camera app.")
            }
        }
    }

    private func join() {
        guard let code = GroupCode(typedCode) else {
            isCodeInvalid = true
            return
        }
        isCodeInvalid = false
        typedCode = ""
        model.join(code)
    }

    @ViewBuilder
    private func membership(_ code: GroupCode) -> some View {
        Section {
            if let problem = model.connectionProblem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Button("Try Again", action: model.reconnect)
            } else if model.peers.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Looking for other devices…")
                }
            }
            ForEach(model.peers) { peer in
                LabeledContent {
                    Text("\(peer.slots) at once")
                } label: {
                    Text(peer.name)
                    Text(peer.system)
                }
            }
        } header: {
            Text("Devices in this group")
        }
        Section {
            DisclosureGroup("Invite Others", isExpanded: $isShowingCode) {
                if let image = Invitation(code: code).qrCode {
                    image.resizable()
                        .scaledToFit()
                        .frame(maxWidth: 220)
                        .padding(12)
                        .background(.white, in: .rect(cornerRadius: 12))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("QR code to join this group")
                }
                Text(code.text)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("groupCode")
            }
            Button("Leave Group", role: .destructive, action: model.leaveGroup)
        } footer: {
            Text(
                "Anyone with this code can join and see the work you share. To remove someone, create a new group."
            )
        }
    }

    // MARK: Device

    private var device: some View {
        @Bindable var model = model
        return Section("This device") {
            TextField("Name", text: $model.deviceName).onSubmit(model.reconnect)
        }
    }

    private var elevationData: some View {
        Section {
            ForEach(model.tiles, id: \.self) { tile in
                let canDelete = model.deletableTiles.contains(tile)
                HStack {
                    Text(tile.description).monospaced()
                    Spacer()
                    if canDelete {
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(tile) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    } else {
                        Text("Included").foregroundStyle(.secondary)
                    }
                }
            }
            Button("Import HGT Files…") { isImporting = true }
            if let tileProblem { Text(tileProblem).foregroundStyle(.red) }
        } header: {
            Text("Elevation data")
        } footer: {
            Text(
                "Only the device that starts a job needs the data. To download more, choose an area on one of the maps. SRTM data courtesy of the U.S. Geological Survey. Downloads: Terrain Tiles."
            )
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [UTType(filenameExtension: "hgt") ?? .data, .gzip],
            allowsMultipleSelection: true,
            onCompletion: importTiles
        )
    }

    private func importTiles(_ result: Result<[URL], any Error>) {
        tileProblem = nil
        Task {
            do {
                for file in try result.get() {
                    let isAccessible = file.startAccessingSecurityScopedResource()
                    defer { if isAccessible { file.stopAccessingSecurityScopedResource() } }
                    try await model.tileStore.importTile(from: file)
                }
            } catch {
                tileProblem = error.localizedDescription
            }
            await model.refreshTiles()
        }
    }

    private func delete(_ tile: TileID) {
        Task {
            do { try await model.tileStore.delete(tile) } catch { tileProblem = error.localizedDescription }
            await model.refreshTiles()
        }
    }

    private var log: some View {
        Section("Log") {
            ForEach(model.log.prefix(30)) { entry in
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.date, format: .dateTime.hour().minute().second()).foregroundStyle(.secondary)
                    Text(entry.text)
                }
                .font(.footnote)
            }
        }
    }
}
