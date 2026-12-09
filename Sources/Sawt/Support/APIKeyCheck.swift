import Foundation

/// Asks OpenAI whether an API key works, by listing models (no cost).
enum APIKeyCheck {
    enum Result: Equatable {
        case valid
        case rejected
        /// The key couldn't be checked (network problem, OpenAI unavailable).
        case unknown(String)
    }

    static func check(_ key: String) async -> Result {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200: return .valid
            case 401: return .rejected
            default: return .unknown("OpenAI answered with HTTP \(status)")
            }
        } catch {
            return .unknown(error.localizedDescription)
        }
    }
}
