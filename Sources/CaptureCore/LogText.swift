import Foundation

/// Text that is safe to log publicly about an error. Error descriptions can carry paths, file names,
/// URLs or server-supplied text, so only the error's type and, for an `NSError`, its domain and code
/// are kept: enough to tell failures apart in Console, nothing user-derived.
public enum LogText {
    public static func describe(_ error: Error) -> String {
        if type(of: error) is NSError.Type || isBridgedNSError(error) {
            let ns = error as NSError
            return "\(ns.domain) \(ns.code)"
        }
        // Swift enums: the case name without its associated values.
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum, let label = mirror.children.first?.label {
            return "\(type(of: error)).\(label)"
        }
        if mirror.displayStyle == .enum { return "\(type(of: error)).\(error)" }
        return String(describing: type(of: error))
    }

    private static func isBridgedNSError(_ error: Error) -> Bool {
        // CocoaError, URLError and POSIXError bridge to NSError and carry domain and code.
        error is CocoaError || error is URLError || error is POSIXError
    }
}
