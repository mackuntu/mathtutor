import SwiftUI

/// Drives one grading session: upload, picker fallback, results, mark flips.
@MainActor
final class GraderModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case grading
        case result
        /// Serial missing/unknown: owner picks the worksheet; the photo is kept.
        case picking(serial: String?)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: GradeResult?
    @Published private(set) var photo: UIImage?
    @Published private(set) var recent: [RecentWorksheet] = []
    @Published private(set) var loadingRecent = false
    @Published var errorMessage: String?

    private let api: GraderAPI
    private let prepare: (UIImage) -> Data
    private var jpeg: Data?

    init(api: GraderAPI, prepare: @escaping (UIImage) -> Data = ImagePrep.jpegForUpload) {
        self.api = api
        self.prepare = prepare
    }

    /// New photo from the camera or library.
    func grade(_ image: UIImage) async {
        photo = image
        result = nil
        jpeg = prepare(image)
        await upload(worksheetId: nil)
    }

    /// Owner picked the worksheet after the serial couldn't be used.
    func pick(_ worksheet: RecentWorksheet) async {
        await upload(worksheetId: worksheet.id)
    }

    func loadRecent() async {
        loadingRecent = true
        defer { loadingRecent = false }
        do {
            recent = try await api.recentWorksheets()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Tap on a mark: cycle it locally at once, then save; revert if saving fails.
    func flip(_ number: Int) async {
        guard let current = result, let previous = mark(of: number) else { return }
        let next = previous.next
        setMark(number, to: next)
        do {
            _ = try await api.setMarks(worksheetId: current.worksheetId, marks: [number: next])
        } catch {
            // Undo only if nothing changed this mark since (a later tap wins).
            if mark(of: number) == next { setMark(number, to: previous) }
            errorMessage = "Couldn't save the change. \(error.localizedDescription)"
        }
    }

    private func mark(of number: Int) -> Mark? {
        result?.problems.first { $0.number == number }?.mark
    }

    private func setMark(_ number: Int, to mark: Mark) {
        guard var current = result,
            let index = current.problems.firstIndex(where: { $0.number == number })
        else { return }
        current.problems[index].mark = mark
        result = current
    }

    func reset() {
        phase = .idle
        result = nil
        photo = nil
        jpeg = nil
    }

    private func upload(worksheetId: String?) async {
        guard let jpeg else { return }
        let before = phase
        phase = .grading
        do {
            result = try await api.grade(jpeg: jpeg, worksheetId: worksheetId)
            phase = .result
        } catch APIError.needsPicker(let serial) {
            phase = .picking(serial: serial)
            await loadRecent()
        } catch {
            errorMessage = error.localizedDescription
            // A failed pick keeps the picker open for another try.
            phase = worksheetId == nil ? .idle : before
        }
    }
}
