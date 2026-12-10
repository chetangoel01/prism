import SwiftUI

/// Settings → Devices, as the Mac's: a device asking to connect, with its number, Don't Allow and Allow; then the server
/// and every device with a key, each but the server and this one with Remove… in a swipe. A code to add one is made on a
/// Mac, as the helper makes codes only for Macs.
struct DeviceSettings: View {
    @Binding var devices: [Devices.Device]?
    @Environment(Store.self) private var store
    @State private var failure: String?
    @State private var removing: Devices.Device?
    @State private var isWorking = false

    private var asking: [JoinRequest] { store.joining.filter(\.isCurrent) }

    var body: some View {
        List {
            if !asking.isEmpty {
                Section("Asking to Connect") {
                    ForEach(asking) { request in
                        AskingRow(request: request, isWorking: isWorking) { allow in answer(request, allow: allow) }
                    }
                }
            }
            Section {
                if let failure, devices == nil {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                } else if devices == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(devices ?? []) { device in
                    let isThis = device.id == Helper.pairing?.id
                    HStack(spacing: 12) {
                        Image(systemName: device.symbol)
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 34)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text(Self.line(device, isThis: isThis)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        if device.kind != "server" && !isThis {
                            Button("Remove…", systemImage: "minus.circle") { removing = device }.tint(.red).disabled(isWorking)
                        }
                    }
                    .contextMenu {
                        if device.kind != "server" && !isThis {
                            Button("Remove…", systemImage: "minus.circle", role: .destructive) { removing = device }.disabled(isWorking)
                        }
                    }
                }
            } footer: {
                Text("To add one, open Prism on it and connect, or make a code on a Mac in Settings → Devices.")
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { device in
            Button("Remove", role: .destructive) { remove(device) }
        } message: { _ in
            Text("It can’t reach \(Helper.serverName) until it connects again and is allowed.")
        }
        .refreshable { await store.pulled { await load() } }
        .task {
            // Requests to connect come with the downloads list; this page reads it as Home does.
            while !Task.isCancelled {
                await load()
                await store.loadJoining()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        // A device allowed here or elsewhere joins the list.
        .onChange(of: asking.map(\.id)) { Task { await load() } }
    }

    /// "The server · always allowed", "This iPhone · added Dec 1", "Added Dec 7 · seen 1 hr. ago".
    private static func line(_ device: Devices.Device, isThis: Bool) -> String {
        if device.kind == "server" { return "The server · always allowed" }
        let added = device.added.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month(.abbreviated).day()) }
        let seen = device.seen.map { "seen " + Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)) }
        return ([isThis ? "This \(Helper.device)" : nil, added.map { isThis ? "added \($0)" : "Added \($0)" }, isThis ? nil : seen]
            .compactMap { $0 }).joined(separator: " · ")
    }

    private func load() async {
        do {
            let read: Devices = try await Helper.call("devices")
            (devices, failure) = (read.devices, nil)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func answer(_ request: JoinRequest, allow: Bool) {
        isWorking = true
        Task {
            store.showing(request)     // Answered here: no sheet for it over the tabs.
            await store.answer(request, allow: allow)
            await load()
            isWorking = false
        }
    }

    private func remove(_ device: Devices.Device) {
        isWorking = true
        Task {
            do {
                let read: Devices = try await Helper.call("removeDevice", ["id": device.id])
                devices = read.devices
            } catch {
                store.alert = changeProblem(error)
            }
            isWorking = false
        }
    }
}

/// A device asking to connect: what it is, its number, Don't Allow and Allow.
private struct AskingRow: View {
    let request: JoinRequest
    let isWorking: Bool
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: request.symbol)
                    .font(.system(size: 17))
                    .foregroundStyle(.tint)
                    .frame(width: 36, height: 36)
                    .background(.tint.opacity(0.14), in: .rect(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.name).fontWeight(.semibold)
                    Text("\(request.model) · asked \(Date(timeIntervalSince1970: request.asked).formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(request.number)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .tracking(3)
                    .accessibilityLabel(request.number.map(String.init).joined(separator: " "))
            }
            HStack {
                Button("Don’t Allow") { answer(false) }.buttonStyle(.bordered)
                Button("Allow") { answer(true) }.buttonStyle(.borderedProminent)
            }
            .disabled(isWorking)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }
}
