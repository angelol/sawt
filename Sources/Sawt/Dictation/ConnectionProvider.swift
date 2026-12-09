import Foundation
import SawtCore

/// Hands out Realtime connections. Keeps one spare connection open ahead of time
/// so a dictation doesn't wait for the WebSocket handshake (R2.4). A spare is
/// replaced before it gets near the 60-minute session limit (R5.7) and is never
/// reused for a second dictation.
final class ConnectionProvider {
    private static let maxSpareAge: TimeInterval = 50 * 60
    private var spare: RealtimeClient?

    /// A connection for a new dictation: the spare if it is still good, else a new one.
    func take(apiKey: String) -> RealtimeClient {
        if let s = spare, s.isUsable, Date().timeIntervalSince(s.createdAt) < Self.maxSpareAge {
            spare = nil
            Log.debug("connection: using pre-opened connection (open: \(s.openedAt != nil))")
            return s
        }
        spare?.close()
        spare = nil
        Log.debug("connection: opening a new connection")
        let client = RealtimeClient(apiKey: apiKey)
        client.connect()
        return client
    }

    /// Opens a spare connection if there is none.
    func prepareSpare(apiKey: String?) {
        guard let apiKey else { return }
        if let s = spare, s.isUsable, Date().timeIntervalSince(s.createdAt) < Self.maxSpareAge { return }
        spare?.close()
        let client = RealtimeClient(apiKey: apiKey)
        client.onClose = { [weak self, weak client] error in
            guard let self, let client, self.spare === client else { return }
            Log.debug("connection: spare connection closed\(error.map { ": \($0.localizedDescription)" } ?? "")")
            self.spare = nil  // replaced lazily on the next dictation
        }
        client.connect()
        spare = client
    }

    func discardSpare() {
        spare?.close()
        spare = nil
    }
}
