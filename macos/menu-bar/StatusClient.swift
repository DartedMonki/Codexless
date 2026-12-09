import Foundation
import Network

struct MenuStatus: Decodable, Sendable {
    let version: Int
    let requests: Int
    let lastRequestAt: Double?
    let runningAgents: Int
    let awaitingApproval: Int
    let commandJobs: Int?

    var isBusy: Bool {
        requests > 0 || runningAgents > 0 || awaitingApproval > 0 || (commandJobs ?? 0) > 0
    }
}

@MainActor
final class StatusClient {
    private let endpoint: NWEndpoint
    private var connection: NWConnection?
    private var pending: [(MenuStatus?) -> Void] = []
    private var timeout: Task<Void, Never>?
    private var received = Data()

    init(socket: URL) {
        endpoint = .unix(path: socket.path)
    }

    func read(_ completion: @escaping (MenuStatus?) -> Void) {
        pending.append(completion)
        guard connection == nil else { return }
        let request = NWConnection(to: endpoint, using: .tcp)
        connection = request
        received = Data()
        request.stateUpdateHandler = { [weak self, weak request] state in
            MainActor.assumeIsolated {
                guard let self, let request, self.connection === request else { return }
                switch state {
                case .ready: self.receive(from: request)
                case .failed, .waiting: self.finish(nil)
                default: break
                }
            }
        }
        request.start(queue: .main)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            if !Task.isCancelled { self?.finish(nil) }
        }
    }

    private func receive(from request: NWConnection) {
        request.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self, weak request] bytes, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, let request, self.connection === request else { return }
                if let bytes { self.received.append(bytes) }
                if self.received.count > 1_024 || error != nil {
                    self.finish(nil)
                } else if complete || self.received.last == 0x0A {
                    let status = try? JSONDecoder().decode(MenuStatus.self, from: self.received)
                    self.finish(status?.version == 1 ? status : nil)
                } else {
                    self.receive(from: request)
                }
            }
        }
    }

    private func finish(_ status: MenuStatus?) {
        timeout?.cancel()
        timeout = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        let completions = pending
        pending.removeAll()
        for completion in completions { completion(status) }
    }
}
