import SwiftUI

/// Drives one grading session: upload, picker fallback, result.
@MainActor
final class GraderModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case grading
        case result
        /// Serial missing/unknown: owner picks the worksheet; the photo is kept.
        case picking(serial: String?)
    }

    /// Why the last upload, or loading the picker's sheets, failed.
    struct Failure: Equatable {
        let message: String
        /// False until the Grade tab, which shows it, was in front.
        var seen = false
    }

    @Published private(set) var phase: Phase = .idle
    /// The graded sheet, set in the `result` phase.
    @Published private(set) var editor: ResultEditor?
    @Published private(set) var photo: UIImage?
    @Published private(set) var recent: [RecentWorksheet] = []
    @Published private(set) var loadingRecent = false
    /// Stays until dismissed or the next try.
    @Published private(set) var failure: Failure?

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
        editor = nil
        jpeg = prepare(image)
        await upload(worksheetId: nil)
    }

    /// Owner picked the worksheet after the serial couldn't be used.
    func pick(_ worksheet: RecentWorksheet) async {
        await upload(worksheetId: worksheet.id)
    }

    func loadRecent() async {
        failure = nil
        loadingRecent = true
        defer { loadingRecent = false }
        do {
            recent = try await api.recentWorksheets(childId: nil)
        } catch {
            // Too late to matter once a sheet is picked.
            guard case .picking = phase else { return }
            failure = Failure(
                message: "Couldn't load the recent sheets. \(error.localizedDescription)")
        }
    }

    func failureSeen() { failure?.seen = true }

    func dismissFailure() { failure = nil }

    func reset() {
        phase = .idle
        editor = nil
        photo = nil
        jpeg = nil
        failure = nil
    }

    private func upload(worksheetId: String?) async {
        guard let jpeg else { return }
        let before = phase
        phase = .grading
        failure = nil
        do {
            let result = try await api.grade(jpeg: jpeg, worksheetId: worksheetId)
            editor = ResultEditor(result: result, api: api)
            phase = .result
        } catch APIError.needsPicker(let serial) {
            phase = .picking(serial: serial)
            await loadRecent()
        } catch {
            failure = Failure(
                message: "Couldn't grade the photo. \(error.localizedDescription)")
            // A failed pick keeps the picker open for another try.
            phase = worksheetId == nil ? .idle : before
        }
    }
}
