// SPDX-License-Identifier: BSD-3-Clause

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Regular files only. Use positioned I/O so verification and export never
/// share a seek cursor. All offsets are bounded by the validated file layout.
final class TransferDiskFile: Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }

    static func source(_ url: URL) throws -> (file: TransferDiskFile, size: Int) {
        let path = try checkedPath(url)
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TransferError.storage }
        let file = TransferDiskFile(fd)
        return (file, try file.size())
    }

    func size() throws -> Int {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let size = Int(exactly: info.st_size) else { throw TransferError.storage }
        return size
    }

    /// There is no path to an in-progress transfer after creation. The OS
    /// reclaims the ciphertext even if the app is killed before cleanup.
    static func spool() throws -> TransferDiskFile {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let path = try checkedPath(url)
        let fd = open(path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw TransferError.storage }
        let file = TransferDiskFile(fd)
        guard unlink(path) == 0 else { throw TransferError.storage }
        return file
    }

    private static func checkedPath(_ url: URL) throws -> String {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0) else { throw TransferError.storage }
        return path
    }

    func read(at offset: Int, count: Int, shortRead: TransferError = .storage) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { throw TransferError.storage }
            var done = 0
            while done < count {
                let n = pread(descriptor, base.advanced(by: done), count - done, off_t(offset + done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw n == 0 ? shortRead : TransferError.storage }
                done += n
            }
        }
        return data
    }

    func write(_ data: Data, at offset: Int) throws {
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { throw TransferError.storage }
            var done = 0
            while done < buffer.count {
                let n = pwrite(descriptor, base.advanced(by: done), buffer.count - done, off_t(offset + done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw TransferError.storage }
                done += n
            }
        }
    }

    private static func sync(_ fd: Int32) -> Bool {
        while fsync(fd) != 0 {
            if errno != EINTR { return false }
        }
        return true
    }

    /// Use the system replacement directory on Apple platforms. An abrupt
    /// termination must not expose partial plaintext to Files or a provider.
    /// Foundation errors can include private file paths. Keep the same
    /// storage error contract for FileManager and POSIX failures.
    static func publish(_ layout: FileLayout, in folder: URL, write: (TransferDiskFile) throws -> Void) throws {
        do {
            try publishExclusively(layout, in: folder, write: write)
        } catch let error as TransferError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw TransferError.storage
        }
    }

    /// Never replace an existing file, including a symlink or racing creation.
    private static func publishExclusively(_ layout: FileLayout, in folder: URL,
                                           write: (TransferDiskFile) throws -> Void) throws {
        guard layout.name == layout.suggestedName else { throw TransferError.unsafeName }
        let dir = open(try checkedPath(folder), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw TransferError.storage }
        defer { close(dir) }
        var existing = stat()
        guard fstatat(dir, layout.name, &existing, AT_SYMLINK_NOFOLLOW) != 0 else {
            throw TransferError.alreadyExists
        }
        guard errno == ENOENT else { throw TransferError.storage }

        #if canImport(Darwin)
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: folder, create: true)
        let scratchPath = try checkedPath(scratch)
        defer { rmdir(scratchPath) }
        let staging = open(scratchPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard staging >= 0 else { throw TransferError.storage }
        defer { close(staging) }
        #else
        let staging = dir
        #endif
        let temporary = ".noble-\(UUID().uuidString).part"
        let fd = openat(staging, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw TransferError.storage }
        let file = TransferDiskFile(fd)
        defer { unlinkat(staging, temporary, 0) }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                              ofItemAtPath: scratch.appendingPathComponent(temporary).path)
        #endif
        try write(file)
        try Task.checkCancellation()
        try withExtendedLifetime(file) {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_size == layout.size, sync(fd) else {
                throw TransferError.storage
            }
            try Task.checkCancellation()
            #if canImport(Darwin)
            let result = renameatx_np(staging, temporary, dir, layout.name, UInt32(RENAME_EXCL))
            #else
            let result = linkat(staging, temporary, dir, layout.name, 0)
            #endif
            guard result == 0 else {
                throw errno == EEXIST ? TransferError.alreadyExists : TransferError.storage
            }
            // A successful rename is final even on providers that do not
            // support directory sync.
            _ = sync(dir)
        }
    }
}
