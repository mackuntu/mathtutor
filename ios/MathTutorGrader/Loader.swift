import SwiftUI

/// Loads one thing from the server. A failed reload keeps what was loaded before.
@MainActor
final class Loader<Value>: ObservableObject {
    @Published private(set) var value: Value?
    /// Why the last load failed.
    @Published private(set) var error: String?

    private let fetch: @MainActor () async throws -> Value
    private var latest = 0

    init(_ fetch: @escaping @MainActor () async throws -> Value) {
        self.fetch = fetch
    }

    func load() async {
        latest += 1
        let load = latest
        error = nil
        // Its own task, so it finishes even when the screen that asked for it goes away.
        await Task {
            do {
                let value = try await fetch()
                if load == latest { self.value = value }
            } catch {
                if load == latest { self.error = error.localizedDescription }
            }
        }.value
    }
}

/// The loaded value, or a spinner, or what went wrong with a way to try again.
struct Loading<Value, Content: View>: View {
    @ObservedObject var loader: Loader<Value>
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        // A container, so `task` on this view runs once and not for each of the states.
        ZStack {
            if let value = loader.value {
                content(value)
                    .safeAreaInset(edge: .bottom) {
                        if let error = loader.error { StaleNotice(error: error) }
                    }
            } else if let error = loader.error {
                Notice(
                    title: "Couldn't load", systemImage: "exclamationmark.triangle", text: error,
                    button: "Try again"
                ) { Task { await loader.load() } }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Fills a screen that has nothing to show: why, and what to do.
struct Notice: View {
    let title: String
    let systemImage: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(text)
        } actions: {
            Button(button, action: action).buttonStyle(.borderedProminent)
        }
    }
}

/// Over what was loaded before, when a reload fails.
private struct StaleNotice: View {
    let error: String
    private let shape = RoundedRectangle(cornerRadius: 12)

    var body: some View {
        Label {
            Text("Couldn't refresh. \(error)")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: shape)
        .overlay(shape.strokeBorder(.orange))
        .padding()
        // Leaves room for the list.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
