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
                        if let error = loader.error {
                            ErrorNotice(text: "Couldn't refresh. \(error)")
                        }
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

/// Says what failed at the edge of a screen that still has something to show.
struct ErrorNotice: View {
    let text: String
    /// Without it the notice stays until the next try.
    var onDismiss: (() -> Void)?
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    private let shape = RoundedRectangle(cornerRadius: 12)

    var body: some View {
        HStack(spacing: 0) {
            Label {
                Text(text)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if let actionTitle, let action {
                Spacer(minLength: 8)
                Button(actionTitle, action: action)
                    .font(.callout.weight(.semibold))
            }
            if let onDismiss {
                Spacer(minLength: 8)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-12)
                .accessibilityLabel("Dismiss")
            }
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
