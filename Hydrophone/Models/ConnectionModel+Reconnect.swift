import Foundation

extension ConnectionModel {
    /// Why the saved connection isn't up, for the sidebar's status line.
    enum ServerProblem: Equatable {
        /// No usable answer. Retried in the background until there is one.
        case unavailable
        /// The server refused the login. Retrying can't help until it changes.
        case loginRejected
    }

    /// Keeps checking a server that didn't answer, then reconnects. The checks
    /// leave `state` alone so Settings doesn't flicker, and any newer connect
    /// or disconnect retires them through the generation.
    func reconnectWhenAvailable(_ candidate: ServerCredentials, generation: Int) {
        Task { [weak self, client] in
            var delay = self?.reconnectDelay ?? .seconds(5)
            while true {
                try? await Task.sleep(for: delay)
                guard generation == self?.connectionGeneration else { return }
                delay = min(delay * 2, .seconds(60))
                do throws(SubsonicError) {
                    _ = try await client.testConnection(candidate)
                } catch {
                    // A refusal is an answer: let the reconnect report it.
                    guard error.isLoginRejection else { continue }
                }
                guard generation == self?.connectionGeneration else { return }
                await self?.refresh()
                return
            }
        }
    }
}
