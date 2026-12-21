import Foundation

/// What `DropBatcher`, `LinkCopier` and `RemoteSync` share with the engine that owns them:
/// its store and services, its clock, and the HUD. `CaptureEngine` is the only conformer.
@MainActor
protocol EngineContext: AnyObject {
    var signedIn: Bool { get }
    var settings: AppSettings { get }
    var store: LocalStore { get }
    var queue: UploadQueue { get }
    var api: CaptureAPI { get }
    var writer: ClipboardWriting { get }
    func now() -> Date
    /// Shows a message in the HUD.
    func announce(_ message: String)
    /// Re-reads the records the menu shows.
    func reload() async
    /// Stores fresh links for a record; returns it updated, or nil if it's gone.
    func save(_ remote: RemoteCapture, for id: UUID, at now: Date) async -> CaptureRecord?
    /// Whether these pixels are being captured on this Mac right now.
    func isIngesting(_ pixelHash: String) -> Bool
}
