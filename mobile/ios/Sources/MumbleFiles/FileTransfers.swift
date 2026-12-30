// SPDX-License-Identifier: BSD-3-Clause

import Foundation

/// State belongs to one FileTransfers actor. No mutable job, handshake,
/// session or chunk writer crosses an actor boundary.
final class FileJob {
    var info: FileTransfer
    let contact: FileContact
    var pin: FilePin?
    var approved = false
    var sender: SendingHandshake?
    var comparisonAfter: ContinuousClock.Instant?
    var receiver: ReceivingHandshake?
    var session: FileSession?
    var outgoing: OutgoingFile?
    var password: FilePassword?
    var index = 0
    var pending: FileChunk?
    var awaitingRelay = false
    var nextSend = ContinuousClock.now
    var receipt = false
    var remoteWaiting = false
    var incoming: IncomingFile?
    var cipher: FileCipher?
    var attempts = 5
    var ready: ReadyFile?
    var reserved: FileContent? { ready?.content ?? incoming?.manifest.content }
    var retireAfterSave = false
    var worker: Task<Void, Never>?
    var pacing: Task<Void, Never>?
    var deadline: ContinuousClock.Instant?

    init(peer: FilePeer, incoming: Bool, contact: FileContact, pin: FilePin?) {
        info = FileTransfer(peer: peer, incoming: incoming, phase: incoming ? .handshaking : .preparing)
        self.contact = contact
        self.pin = pin
    }
}

/// Only one password derivation or large file pass at a time, independent
/// of audio, routing, incoming chunks and the user interface.
actor FileWorker {
    static let shared = FileWorker()

    func prepare(url: URL, mime: String, name: String?, limits: FileLimits, sender: Data, protected: Bool) throws -> OutgoingFile {
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        let snapshot = try FileSnapshot(url: url, mime: mime, chunkSize: limits.chunkSize,
                                        limit: limits.maximumPlaintext, name: name)
        return try snapshot.seal(sender: sender, protected: protected)
    }

    func manifest(_ builder: ManifestBuilder, password: FilePassword?) throws -> Record {
        try builder.sign(password: password)
    }

    func unlock(_ manifest: VerifiedManifest, password: FilePassword) throws -> FileCipher {
        try manifest.unlock(password: password)
    }

    func verify(_ file: SealedFile, cipher: FileCipher) throws -> ReadyFile {
        try file.verify(using: cipher)
    }

    func save(_ file: ReadyFile, in folder: URL, name: String?,
              trust: FileTrust, pin: FilePin, contact: FileContact) throws {
        try Task.checkCancellation()
        try trust.require(pin, for: contact)
        #if canImport(Darwin)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        #endif
        try file.save(in: folder, as: name)
    }
}

public actor FileTransfers {
    static let maximumJobs = 4
    package typealias Transport = @Sendable (FilePeer, FilePacket) async throws -> Void
    let identity: TransferIdentity
    let trust: FileTrust
    let certificate: Data
    let connection: UUID
    let transport: Transport
    var limits: FileLimits
    var jobs: [UUID: FileJob] = [:]
    var state = FileTransferState()
    public nonisolated let updates: AsyncStream<FileTransferState>
    let snapshots: AsyncStream<FileTransferState>.Continuation
    private var timeout: Task<Void, Never>?
    var writer: Task<Void, Never>?
    var queue: [FileWrite] = []

    #if canImport(Security)
    package static func device(certificate: Data, connection: UUID, limits: FileLimits,
                               transport: @escaping Transport) throws -> FileTransfers {
        try FileTransfers(certificate: certificate, connection: connection, limits: limits,
                          trust: .device, transport: transport)
    }
    #endif

    init(certificate: Data, connection: UUID, limits: FileLimits, trust: FileTrust,
         transport: @escaping Transport) throws {
        guard !certificate.isEmpty else { throw TransferError.unavailable }
        self.certificate = certificate
        self.connection = connection
        self.limits = limits
        self.trust = trust
        self.transport = transport
        identity = try trust.identity()
        (updates, snapshots) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        state.maximumBytes = limits.maximumPlaintext
    }

    public func snapshot() -> FileTransferState { state }

    package func configure(peers: [FilePeer], limits: FileLimits) {
        guard state.available else { return }
        self.limits = limits
        state.maximumBytes = limits.maximumPlaintext
        state.peers = peers.filter { $0.connection == connection && !$0.name.isEmpty }
        for job in Array(jobs.values) {
            if !state.peers.contains(job.info.peer) {
                finish(job, .failed(.unavailable), notify: false)
            } else if job.ready == nil,
                      let layout = job.outgoing?.cipher.content.layout ?? job.incoming?.manifest.content.layout,
                      layout.wireSize > limits.maximum {
                finish(job, .failed(.tooLarge))
            }
        }
        snapshots.yield(state)
    }

    func contact(_ peer: FilePeer) throws -> FileContact {
        guard state.available, state.peers.contains(peer) else { throw TransferError.unavailable }
        return try FileContact(serverCertificate: certificate, username: peer.name)
    }

    public func verifiedContact(_ peer: FilePeer) throws -> ContactVerification? {
        let address = try contact(peer)
        guard let pin = try trust.pin(for: address) else { return nil }
        return try verification(for: peer, fingerprint: pin.fingerprint, pin: pin)
    }

    func verification(for peer: FilePeer, fingerprint: Data, pin: FilePin?) throws -> ContactVerification {
        try ContactVerification(peer: peer, number: FileSafetyNumber(local: identity.fingerprint, peer: fingerprint),
                                pin: pin)
    }

    public func reset(_ displayed: ContactVerification) throws {
        let address = try contact(displayed.peer)
        guard let pin = displayed.pin else { throw TransferError.rejected }
        try trust.reset(address, expected: pin)
        for job in Array(jobs.values) where job.contact == address { finish(job, .cancelled) }
    }

    func create(peer: FilePeer, incoming: Bool) throws -> FileJob {
        let address = try contact(peer)
        guard jobs.count < Self.maximumJobs, !jobs.values.contains(where: {
            $0.info.peer == peer && $0.ready == nil || (!incoming && !$0.info.incoming)
        }) else { throw TransferError.busy }
        let job = try FileJob(peer: peer, incoming: incoming, contact: address, pin: trust.pin(for: address))
        jobs[job.info.id] = job
        return job
    }

    func validateProgress(_ job: FileJob) throws {
        guard jobs[job.info.id] === job, state.available, state.peers.contains(job.info.peer) else {
            throw TransferError.unavailable
        }
        if let end = job.deadline, end <= .now { throw TransferError.timedOut }
    }

    func validate(_ job: FileJob) throws {
        try validateProgress(job)
        if let pin = job.pin { try trust.require(pin, for: job.contact) }
    }

    func publish(_ job: FileJob, _ phase: FileTransfer.Phase, seconds: Int? = nil) {
        job.info.phase = phase
        if let seconds {
            job.deadline = .now + .seconds(seconds)
            scheduleTimeout()
        } else if phase == .ready || phase == .saving || phase.isFinished {
            job.deadline = nil
        }
        if case .verify = phase { job.info.verificationDeadline = job.deadline }
        else { job.info.verificationDeadline = nil }
        publish(job.info)
    }

    func publish(_ info: FileTransfer) {
        state.transfers.removeAll { $0.id == info.id }
        state.transfers.insert(info, at: 0)
        while state.transfers.count > 16, let old = state.transfers.lastIndex(where: { $0.phase.isFinished }) {
            state.transfers.remove(at: old)
        }
        snapshots.yield(state)
    }

    private func scheduleTimeout() {
        guard timeout == nil else { return }
        timeout = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard await self?.expire(now: .now) == true else { return }
            }
        }
    }

    @discardableResult
    func expire(now: ContinuousClock.Instant) -> Bool {
        for job in Array(jobs.values) {
            if let end = job.deadline, end <= now {
                finish(job, .failed(.timedOut))
            } else if let after = job.comparisonAfter, after <= now, let sender = job.sender {
                // Only a sender still waiting for M4 needs a comparison.
                // Reuse the existing deadline timer without extending it.
                job.comparisonAfter = nil
                do {
                    try validate(job)
                    guard let number = try sender.comparisonNumber else { throw TransferError.invalid }
                    publish(job, .comparing(number))
                } catch {
                    fail(job, error)
                }
            }
        }
        if jobs.values.contains(where: { $0.deadline != nil }) { return true }
        timeout = nil
        return false
    }

    func fail(_ job: FileJob, _ error: any Error) {
        finish(job, .failed(error as? TransferError ?? .invalid))
    }

    func finish(_ job: FileJob, _ phase: FileTransfer.Phase, notify: Bool = true) {
        if job.info.phase == .saving, phase != .saved, job.worker != nil {
            // If the exclusive rename already succeeded, the save wins.
            // Otherwise cancel the write and retire its encrypted source.
            job.retireAfterSave = true
            job.worker?.cancel()
            if state.available { return }
        }
        guard jobs.removeValue(forKey: job.info.id) != nil else { return }
        job.worker?.cancel()
        job.pacing?.cancel()
        // A receipt acknowledges verification. Saving or discarding the
        // local copy must not withdraw it while the writer is busy.
        let keepTerminal = phase == .saved || phase == .discarded || phase == .delivered
        queue.removeAll { $0.jobID == job.info.id && (!$0.terminal || !keepTerminal) }
        if notify, job.ready == nil, phase != .delivered, let session = job.session {
            try? enqueue(.record(session, .abort, .map([:])), for: job, terminal: true)
        }
        publish(job, phase)
    }

    public func cancel(_ id: UUID) {
        guard let job = jobs[id], job.info.phase != .saving else { return }
        finish(job, job.ready == nil ? .cancelled : .discarded)
    }

    public func dismiss(_ id: UUID) {
        state.transfers.removeAll { $0.id == id && $0.phase.isFinished }
        snapshots.yield(state)
    }

    package func close() {
        guard state.available else { return }
        state.available = false
        timeout?.cancel()
        writer?.cancel()
        queue.removeAll()
        for job in Array(jobs.values) { finish(job, .cancelled, notify: false) }
        state.peers = []
        state.transfers = []
        snapshots.yield(state)
        snapshots.finish()
    }
}
