// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import Foundation
import Synchronization

/// The community build has no provisioning profile for a group container.
/// Use the App Group's POSIX IPC namespace, with a private object per login.
struct WidgetMemory: Sendable, Equatable {
    let name: String
    private typealias Length = Atomic<UInt32>
    private static let header = MemoryLayout<Length>.stride

    init?(group: String, user: uid_t = getuid()) {
        // Darwin limits the entire shared memory name to PSHMNAMLEN bytes.
        let suffix = String(user, radix: 36).suffix(3)
        let name = group + "/" + suffix
        guard group.hasPrefix("group."), !group.contains("/"), !group.utf8.contains(0),
              name.utf8.count <= PSHMNAMLEN else { return nil }
        self.name = name
    }

    /// A single publisher replaces the name, never a live reader's mapping.
    /// A descriptor opened before replacement still refers to the old, complete object.
    func write(_ data: Data) throws {
        guard !data.isEmpty, data.count <= WidgetSnapshot.maximumFileBytes else {
            throw WidgetSnapshotStore.StoreError.oversized
        }
        if shm_unlink(name) != 0 && errno != ENOENT { throw failure() }
        let fd = OruviOpenWidgetMemory(name, O_RDWR | O_CREAT | O_EXCL)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        let size = Self.header + data.count
        guard ftruncate(fd, off_t(size)) == 0,
              let base = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), base != MAP_FAILED else {
            let error = failure()
            clear()
            throw error
        }
        defer { munmap(base, size) }
        let length = base.bindMemory(to: Length.self, capacity: 1)
        length.initialize(to: Length(0))
        data.copyBytes(to: base.advanced(by: Self.header).assumingMemoryBound(to: UInt8.self), count: data.count)
        length.pointee.store(UInt32(data.count), ordering: .releasing)
    }

    func read() throws -> Data? {
        let fd = OruviOpenWidgetMemory(name, O_RDONLY)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw failure()
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw failure() }
        guard info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw POSIXError(.EACCES) }
        guard info.st_size >= Self.header else { return nil }
        let size = min(Int(info.st_size), Self.header + WidgetSnapshot.maximumFileBytes)
        guard let base = mmap(nil, size, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else { throw failure() }
        defer { munmap(base, size) }
        let count = Int(base.assumingMemoryBound(to: Length.self).pointee.load(ordering: .acquiring))
        guard count > 0 else { return nil } // Writer has not committed the bytes yet.
        guard count <= size - Self.header else { throw WidgetSnapshotStore.StoreError.invalidSnapshot }
        return Data(bytes: base.advanced(by: Self.header), count: count)
    }

    func clear() { shm_unlink(name) }

    private func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
