//
//  ByteReader.swift
//  章鱼快传
//
//  字节流读取器：在连接上维护接收缓冲，提供精确读取 n 字节的 async 接口，
//  解决 TCP 粘包/半包问题。语义与 desktop FrameCodec.ByteReader 一致，
//  但基于 Swift Concurrency 的 CheckedContinuation 实现（Network.framework 为回调式接收）。
//

import Foundation

/// 精确字节读取器。由网络层在收到数据时调用 feed(_:)，由协议层调用 readExactly(_:)。
/// 线程安全：内部用 NSLock 保护缓冲与等待队列。
final class ByteReader {
    private let lock = NSLock()
    private var buffer = Data()
    private var waiters: [Waiter] = []
    private var failure: Error?
    private var ended = false
    /// 等待者唯一 id，用于超时后精确移除单个等待者（不污染整个 reader）。
    private var nextWaiterId: UInt64 = 0

    private struct Waiter {
        let id: UInt64
        let n: Int
        let continuation: CheckedContinuation<Data, Error>
    }

    /// 喂入从 socket 收到的数据。零长度数据会被忽略。
    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        if failure == nil && !ended {
            buffer.append(data)
        }
        let ready = pumpLocked()
        lock.unlock()
        ready.forEach { $0.continuation.resume(returning: $0.data) }
    }

    /// 标记流结束（对端 FIN）。唤醒所有等待者并报错。
    func finish() {
        lock.lock()
        ended = true
        let error = failure ?? FrameError.closed
        failure = error
        let pending = waiters
        waiters.removeAll()
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()
        pending.forEach { $0.continuation.resume(throwing: error) }
    }

    /// 连接出错时调用，唤醒所有等待者。
    func fail(_ error: Error) {
        lock.lock()
        guard failure == nil else { lock.unlock(); return }
        failure = error
        let pending = waiters
        waiters.removeAll()
        buffer.removeAll(keepingCapacity: false)
        lock.unlock()
        pending.forEach { $0.continuation.resume(throwing: error) }
    }

    /// 精确读取 n 字节。
    /// - Parameter timeoutMs: 可选有界超时；到期仅取消本次等待并以 FrameError.timeout 唤醒，
    ///   不影响后续读取（区别于 fail(_:) 会使 reader 永久失效）。
    func readExactly(_ n: Int, timeoutMs: Int64? = nil) async throws -> Data {
        let result: Data = try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let failure {
                lock.unlock()
                continuation.resume(throwing: failure)
                return
            }
            nextWaiterId += 1
            let waiterId = nextWaiterId
            waiters.append(Waiter(id: waiterId, n: n, continuation: continuation))
            let ready = pumpLocked()
            lock.unlock()
            ready.forEach { $0.continuation.resume(returning: $0.data) }
            if let timeoutMs {
                // 即使该等待者已被数据满足也无害：cancelWaiter 找不到 id 时直接返回。
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(timeoutMs) / 1000.0) { [weak self] in
                    self?.cancelWaiter(id: waiterId, error: FrameError.timeout("读取超时 \(timeoutMs)ms"))
                }
            }
        }
        return result
    }

    /// 读取一个控制帧并返回信封。
    /// - Parameter timeoutMs: 可选有界超时，覆盖前缀 + 载荷两次读取的总耗时。
    func readFrame(timeoutMs: Int64? = nil) async throws -> ProtocolEnvelope {
        let startedAt = Date()
        let prefix = try await readExactly(CONTROL_LENGTH_PREFIX_BYTES, timeoutMs: timeoutMs)
        let length = Int(BE.u32(prefix, at: 0))
        guard length > 0, length <= CONTROL_MAX_FRAME_BYTES else {
            throw FrameError.invalidFrame("非法控制帧长度 \(length)")
        }
        // 载荷读取只使用剩余预算，避免两次读取叠加成 2 倍超时。
        let remaining: Int64? = timeoutMs.map { budget in
            max(1, budget - Int64(Date().timeIntervalSince(startedAt) * 1000))
        }
        let jsonData = try await readExactly(length, timeoutMs: remaining)
        return try FrameCodec.decodeEnvelope(jsonData)
    }

    /// 读取数据帧 20 字节头。
    func readDataHeader() async throws -> DataHeader {
        let header = try await readExactly(DATA_HEADER_BYTES)
        return try FrameCodec.decodeDataHeader(header)
    }

    // MARK: - 内部

    /// 超时后精确移除并唤醒一个等待者；已被数据满足时为空操作。
    private func cancelWaiter(id: UInt64, error: Error) {
        lock.lock()
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let waiter = waiters.remove(at: index)
        lock.unlock()
        waiter.continuation.resume(throwing: error)
    }

    /// 在已加锁状态下，把缓冲中已就绪的等待者取出；返回 (等待者, 数据) 列表供解锁后 resume。
    private func pumpLocked() -> [(continuation: CheckedContinuation<Data, Error>, data: Data)] {
        var ready: [(CheckedContinuation<Data, Error>, Data)] = []
        while let first = waiters.first, buffer.count >= first.n {
            waiters.removeFirst()
            let taken = Data(buffer.prefix(first.n))
            buffer.removeSubrange(0..<first.n)
            ready.append((first.continuation, taken))
        }
        return ready
    }
}
