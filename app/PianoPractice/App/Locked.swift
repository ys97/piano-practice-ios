import os

/// A value behind an unfair lock: `Synchronization.Mutex` (iOS 18) for iOS 16.
///
/// `OSAllocatedUnfairLock` allocates its storage once, here in `init`. Taking the lock neither allocates nor does
/// more than `Mutex` does on Darwin, which is also an `os_unfair_lock`, so it is as safe on the audio render thread.
/// Like `Mutex`, it is `Sendable` whatever it holds: the value is only ever reached under the lock.
struct Locked<Value>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ value: Value) { lock = OSAllocatedUnfairLock(uncheckedState: value) }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R { try lock.withLockUnchecked(body) }
}
