import Foundation
import Observation
import STKit

/// Adding ROMs, and what came of it.
@MainActor
@Observable
final class ROMAdder {
    static let shared = ROMAdder()
    private(set) var report: ROMLibrary.Report?
    private(set) var adding = false
    private(set) var times = 0

    @discardableResult
    func add(_ urls: [URL]) async -> ROMLibrary.Report {
        adding = true
        let r = await Task.detached(priority: .userInitiated) { AppSettings.roms.add(urls) }.value
        (adding, report) = (false, r)
        times += 1
        AppSettings.shared.romsNumber += 1
        return r
    }
    func clear() { report = nil }
}
