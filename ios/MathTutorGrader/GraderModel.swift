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

    @Published private(set) var phase: Phase = .idle
    /// The graded sheet, set in the `result` phase.
    @Published private(set) var editor: ResultEditor?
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
        editor = nil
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
            recent = try await api.recentWorksheets(childId: nil)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reset() {
        phase = .idle
        editor = nil
        photo = nil
        jpeg = nil
    }

    private func upload(worksheetId: String?) async {
        guard let jpeg else { return }
        let before = phase
        phase = .grading
        do {
            let result = try await api.grade(jpeg: jpeg, worksheetId: worksheetId)
            editor = ResultEditor(result: result, api: api)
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
