import SwiftUI

/// Shown only when the serial couldn't be read or matched.
struct PickWorksheetView: View {
    let serial: String?
    let worksheets: [RecentWorksheet]
    let loading: Bool
    let onRefresh: () async -> Void
    let onPick: (RecentWorksheet) -> Void

    var body: some View {
        List {
            Section {
                ForEach(worksheets) { worksheet in
                    Button {
                        onPick(worksheet)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(worksheet.childName) · \(worksheet.serial)").font(.body)
                            Text(
                                "\(worksheet.createdDate.formatted(date: .abbreviated, time: .shortened))"
                                    + " · \(worksheet.problemCount) problems · \(Self.label(worksheet.status))"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text(
                    serial.map { "No worksheet matches \($0). Which sheet is this?" }
                        ?? "Couldn't read the serial. Which sheet is this?")
            }
        }
        .overlay {
            if loading && worksheets.isEmpty { ProgressView() }
        }
        .refreshable { await onRefresh() }
    }

    static func label(_ status: String) -> String {
        switch status {
        case "graded": return "graded"
        case "needs_review": return "needs review"
        default: return "not graded"
        }
    }
}
