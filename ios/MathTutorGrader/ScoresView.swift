import SwiftUI

/// Every child's running score. A child opens their sheets.
struct ScoresView: View {
    let api: GraderAPI
    @Binding var showSettings: Bool
    var openManual: () -> Void
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var pairing: PairingSession
    @StateObject private var children: Loader<[ChildSummary]>

    init(api: GraderAPI, showSettings: Binding<Bool>, openManual: @escaping () -> Void) {
        self.api = api
        _showSettings = showSettings
        self.openManual = openManual
        _children = StateObject(wrappedValue: Loader { try await api.children() })
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if settings.hasToken {
                    if children.value == nil,
                        children.error == APIError.unauthorized.localizedDescription
                    {
                        Notice(
                            title: "Disconnected", systemImage: "qrcode",
                            text: APIError.unauthorized.localizedDescription,
                            button: "Scan QR code"
                        ) { pairing.startScan() }
                    } else {
                        Loading(loader: children) { scores($0) }
                    }
                } else {
                    Notice(
                        title: "Not connected", systemImage: "qrcode",
                        text: APIError.notConfigured.localizedDescription, button: "Scan QR code"
                    ) { pairing.startScan() }
                }
            }
            // On appearing, and again when Settings closes with another token or server.
            .task(id: showSettings) { if !showSettings { await children.load() } }
            .navigationTitle("Scores")
            .navigationDestination(for: ChildSummary.self) { ChildSheetsView(api: api, child: $0) }
            .navigationDestination(for: RecentWorksheet.self) { SavedSheetView(api: api, sheet: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SettingsButton(showSettings: $showSettings)
                }
            }
        }
    }

    @ViewBuilder
    private func scores(_ list: [ChildSummary]) -> some View {
        if list.isEmpty {
            Notice(
                title: "No children yet", systemImage: "person.crop.circle.badge.plus",
                text: "Add a child on the site. Their score appears here.", button: "Check again"
            ) { Task { await children.load() } }
        } else if list.contains(where: { $0.totals == nil }) {
            Notice(
                title: "The site needs updating", systemImage: "arrow.triangle.2.circlepath",
                text: "Its version doesn't add up scores yet. Grading still works.",
                button: "Check again"
            ) { Task { await children.load() } }
        } else {
            List(list) { child in
                NavigationLink(value: child) {
                    if let totals = child.totals { ScoreRow(title: child.name, totals: totals) }
                }
            }
            .refreshable { await children.load() }
        }
    }
}

/// A running score: percentage, what it is made of, and the sheets that don't count yet.
struct ScoreRow: View {
    let title: String
    let totals: ChildTotals

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                    Spacer()
                    percent
                }
                VStack(alignment: .leading) {
                    Text(title)
                    percent
                }
            }
            .font(.title3.weight(.semibold))
            Text(
                totals.percent == nil
                    ? "No sheets counted yet" : "\(totals.rightText) · \(totals.sheetsText)"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if totals.needsReview > 0 { ReviewBadge(text: "\(totals.needsReview) to review") }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var percent: some View {
        Text(totals.percentText ?? "").monospacedDigit()
    }
}

/// Marks what waits for the owner, in the color of "?".
struct ReviewBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Mark.check.color.opacity(0.3), in: Capsule())
    }
}
