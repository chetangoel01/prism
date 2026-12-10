import SwiftUI

/// Something that can be deleted for good: its files, its downloads and its request.
enum Deletable: Hashable {
    case movie(tmdb: Int), show(tvdb: Int), download(hash: String), book(id: String)

    var fields: [String: Any] {
        switch self {
        case .movie(let id): ["what": "movie", "id": id]
        case .show(let id): ["what": "show", "id": id]
        case .download(let hash): ["what": "download", "id": hash]
        case .book(let id): ["what": "book", "id": id]
        }
    }
}

/// What the server would delete, worked out there. Deleting goes ahead only if this is still what it finds.
struct DeletePlan: Decodable, Identifiable {
    struct Item: Decodable {
        let kind: String
        let size: Int
    }

    let title, digest: String
    let items: [Item]
    let kindle: Bool
    var id: String { digest }

    var message: String {
        let names = ["library": "library copy", "download": "download", "request": "request", "ebook": "ebook", "audiobook": "audiobook"]
        let parts = items.map { (names[$0.kind] ?? $0.kind) + ($0.size > 0 ? " (\(fileSize($0.size)))" : "") }
        return "Deleted for good: " + parts.formatted(.list(type: .and)) + "."
            + (kindle ? " The copy on the Kindle book server stays." : "")
    }
}

extension View {
    /// Set `request` to ask the server what deleting it would remove. The answer is shown, and a yes deletes it.
    func deletes(_ request: Binding<Deletable?>) -> some View { modifier(Deletes(request: request)) }
}

private struct Deletes: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var request: Deletable?
    @State private var plan: DeletePlan?
    @State private var isDeleting = false

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let request else { return }
                do {
                    let plan: DeletePlan = try await Helper.call("deletePlan", request.fields, timeout: 60)
                    // tests/screens.py says yes with "delete:yes", as it cannot click a dialog. Only the stand-in
                    // server is ever told yes this way.
                    let standIn = ProcessInfo.processInfo.environment["MEDIA_MANAGER_SSH"] != nil
                    if standIn, Preview.word("delete") == "yes" { delete(request, plan) } else { self.plan = plan }
                } catch {
                    store.alert = error.localizedDescription
                    self.request = nil
                }
            }
            .confirmationDialog("Delete “\(plan?.title ?? "")”?", item: $plan) { plan in
                Button("Delete", role: .destructive) {
                    if let request { delete(request, plan) }
                }
            } message: { plan in
                Text(plan.message)
            }
            // Cancel, or a click away. The request stays set while it is being deleted, so it cannot be asked for twice.
            .onChange(of: plan == nil) { _, closed in
                if closed, !isDeleting { request = nil }
            }
    }

    private func delete(_ request: Deletable, _ plan: DeletePlan) {
        isDeleting = true
        Task {
            do {
                let _: Nothing = try await Helper.call("delete", request.fields.merging(["digest": plan.digest]) { $1 }, timeout: 180)
            } catch {
                store.alert = changeProblem(error)
            }
            await store.refreshEverything()
            (self.request, isDeleting) = (nil, false)
        }
    }
}
