import SwiftUI

/// One child's running score and sheets, newest first. Sheets graded from a photo open.
struct ChildSheetsView: View {
    private struct Sheets {
        let totals: ChildTotals?
        let worksheets: [RecentWorksheet]
    }

    let child: ChildSummary
    @StateObject private var sheets: Loader<Sheets>

    init(api: GraderAPI, child: ChildSummary) {
        self.child = child
        _sheets = StateObject(
            wrappedValue: Loader {
                async let children = api.children()
                async let worksheets = api.recentWorksheets(childId: child.id)
                return try await Sheets(
                    totals: children.first { $0.id == child.id }?.totals, worksheets: worksheets)
            })
    }

    var body: some View {
        Loading(loader: sheets) { sheets in
            List {
                if let totals = sheets.totals {
                    Section { ScoreRow(title: "In all", totals: totals) }
                }
                Section {
                    ForEach(sheets.worksheets) { sheet in
                        if sheet.hasMarks == true {
                            NavigationLink(value: sheet) { SheetRow(sheet: sheet) }
                        } else {
                            SheetRow(sheet: sheet)
                        }
                    }
                } header: {
                    Text("Sheets")
                } footer: {
                    Text(footer(sheets.worksheets))
                }
            }
            .refreshable { await self.sheets.load() }
        }
        .task { await sheets.load() }
        .navigationTitle(child.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func footer(_ worksheets: [RecentWorksheet]) -> String {
        if worksheets.isEmpty { return "No sheets yet. Create one on the site." }
        var notes: [String] = []
        if worksheets.contains(where: { $0.hasMarks != true }) {
            notes.append("Only sheets graded from a photo open here.")
        }
        if worksheets.count == APIClient.childWorksheetLimit {
            notes.append("These are the newest \(worksheets.count); older ones are on the site.")
        }
        return notes.joined(separator: " ")
    }
}

private struct SheetRow: View {
    let sheet: RecentWorksheet

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                name
                Spacer()
                score
            }
            VStack(alignment: .leading, spacing: 6) {
                name
                score
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(sheet.createdDate.formatted(date: .abbreviated, time: .omitted))
            Text("\(sheet.createdDate.formatted(date: .omitted, time: .shortened)) · \(sheet.serial)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var score: some View {
        if sheet.status == "needs_review" {
            ReviewBadge(text: sheet.score)
        } else {
            Text(sheet.score)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(sheet.right == nil ? .secondary : .primary)
        }
    }
}

/// A sheet graded before, to look at again or correct. Photos are not stored, so there is none.
struct SavedSheetView: View {
    let sheet: RecentWorksheet
    @StateObject private var editor: Loader<ResultEditor>

    init(api: GraderAPI, sheet: RecentWorksheet) {
        self.sheet = sheet
        _editor = StateObject(
            wrappedValue: Loader {
                ResultEditor(result: try await api.result(worksheetId: sheet.id), api: api)
            })
    }

    var body: some View {
        Loading(loader: editor) { ResultView(photo: nil, editor: $0) }
            .task {
                // Back on this tab: keep the editor, the sheet may have been corrected in Grade.
                if let editor = editor.value { await editor.refresh() } else { await editor.load() }
            }
            .navigationTitle(sheet.createdDate.formatted(date: .abbreviated, time: .omitted))
            .navigationBarTitleDisplayMode(.inline)
    }
}
