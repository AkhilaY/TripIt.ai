import Foundation
import OSLog

/// What StoreKit wrote to this app's log during a purchase, and errors spelled out with their causes. A purchase
/// Apple turns down can reach the app as a plain "cancelled"; the reason is only in the log. Account details are
/// taken out.
enum StoreLog {
    static func lines(since start: Date) async -> [String] {
        await Task.detached(priority: .userInitiated) { () -> [String] in
            guard let log = try? OSLogStore(scope: .currentProcessIdentifier),
                  let entries = try? log.getEntries(at: log.position(date: start)) else { return ["(log not readable)"] }
            var found: [String] = []
            for entry in entries {
                guard let line = entry as? OSLogEntryLog, line.date >= start else { continue }
                let text = line.composedMessage
                let fromStore = line.subsystem.localizedCaseInsensitiveContains("storekit") || line.sender == "StoreKit"
                let names = ["AMSError", "ASDError", "SKError", "SKInternalError", "StoreKitError"]
                guard fromStore || names.contains(where: { text.contains($0) }) else { continue }
                // The connection chatter says nothing, and StoreKit repeats an error when it holds off retrying.
                if text.hasPrefix("AAFService") || text.hasPrefix("AppTransaction throttled") { continue }
                // Errors in full: the reason is the last of several nested inside.
                found.append(String(clean(text).prefix(text.contains("Error Domain=") ? 5000 : 300)))
            }
            return Array(found.suffix(25))
        }.value
    }

    /// "StoreKit.StoreKitError 2 > AMSErrorDomain 100": the error and everything that caused it.
    static func describe(_ error: Error) -> String {
        var parts = [String(String(describing: error).prefix(120))]
        var waiting: [NSError] = [error as NSError]
        while !waiting.isEmpty, parts.count < 9 {
            let e = waiting.removeFirst()
            parts.append("\(e.domain) \(e.code)")
            waiting += e.underlyingErrors.map { $0 as NSError }  // one or several
        }
        return clean(parts.joined(separator: " > "))
    }

    /// Without emails, links and long numbers or ids.
    static func clean(_ text: String) -> String {
        var out = text
        for (pattern, name) in [("https?://\\S+", "<link>"), ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+", "<email>"),
                                ("[0-9A-Fa-f-]{16,}", "<id>"), ("[0-9]{6,}", "<number>")] {
            out = out.replacingOccurrences(of: pattern, with: name, options: .regularExpression)
        }
        return out
    }
}
