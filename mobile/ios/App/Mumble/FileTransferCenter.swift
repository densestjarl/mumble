// SPDX-License-Identifier: BSD-3-Clause

import Foundation
import MumbleKit
import Observation

/// One instance per connection. Closing a sheet keeps transfers running.
/// Disconnecting retires the instance even if a picker is still on screen.
@Observable @MainActor
final class FileTransferCenter: Identifiable {
    let id: UUID
    private let client: MumbleClient
    private(set) var service: FileTransfers?
    private(set) var state: FileTransferState?
    private(set) var changing = false
    private(set) var error: TransferError?
    private var retired = false
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var observer: Task<Void, Never>?

    init(client: MumbleClient) {
        self.client = client
        id = client.connectionID
    }

    var transfers: [FileTransfer] { state?.transfers ?? [] }
    var peers: [FilePeer] { state?.peers ?? [] }
    var needsAction: Int { transfers.filter { $0.phase.needsAction }.count }
    var hasOpenTransfers: Bool { transfers.contains { !$0.phase.isFinished } }

    func setEnabled(_ enabled: Bool) {
        guard !retired, !changing, enabled != (service != nil) else { return }
        changing = true
        error = nil
        operation = Task { [weak self, client] in
            defer { self?.changing = false }
            do {
                if enabled {
                    let service = try await client.enableFileTransfers()
                    guard !Task.isCancelled else { return }
                    self?.observe(service)
                } else {
                    try await client.disableFileTransfers()
                    self?.clear()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = error as? TransferError ?? .unavailable
            }
        }
    }

    private func observe(_ active: FileTransfers) {
        service = active
        observer = Task { [weak self] in
            for await update in active.updates {
                guard !Task.isCancelled, self?.service === active, update.available else { break }
                self?.state = update
            }
            if self?.service === active { self?.clear() }
        }
    }

    private func clear() {
        observer?.cancel()
        observer = nil
        state = nil
        service = nil
    }

    func retire() {
        retired = true
        operation?.cancel()
        clear()
    }
}
