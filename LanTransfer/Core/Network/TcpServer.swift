//
//  TcpServer.swift
//  章鱼快传
//
//  TCP 监听服务：控制连接与数据连接共用 45211，靠首帧 HELLO.channel 分流，
//  先回 HELLO_ACK。与桌面 TcpServer.ts、Android TcpServer.kt 行为一致。
//
//  注意：iOS 上 App 进入后台后监听会被系统挂起，因此本 App 仅支持前台传输。
//

import Foundation
import Network

/// TCP 监听失败通知。TcpServer 的 stateUpdateHandler 在私有 queue 上回调，
/// 通过 NotificationCenter 透传给 @MainActor 的 AppState，由其切回主线程提示用户
/// 并在本地网络权限授权后重建监听（不在 TcpServer 内自动重建，避免失败循环）。
extension Notification.Name {
    static let lanTransferServerDidFail = Notification.Name("LanTransferServerDidFail")
}

enum TcpServerNotificationKey {
    static let message = "message"
}

final class TcpServer {
    /// listener 的读写跨越 start/stop（MainActor）与 stateUpdateHandler（私有 queue），
    /// 统一用锁保护；_listener 为实际存储，listener 为加锁访问器。
    private var _listener: NWListener?
    private let listenerLock = NSLock()
    private var listener: NWListener? {
        get {
            listenerLock.lock()
            defer { listenerLock.unlock() }
            return _listener
        }
        set {
            listenerLock.lock()
            _listener = newValue
            listenerLock.unlock()
        }
    }

    /// 最近一次监听状态，与 _listener 共用 listenerLock 保护。
    /// AppState 通过 isReady 做幂等判断：监听仍在跑就不再 stop/start，
    /// 避免 NWListener.cancel() 释放端口未完成时立刻重建触发 NWError 48。
    private enum ListenerState {
        case stopped
        case waiting
        case ready
        case failed
    }
    private var _listenerState: ListenerState = .stopped

    /// 监听是否已真正就绪。false 包括「尚未启动 / waiting / failed / 已停止」。
    var isReady: Bool {
        listenerLock.lock()
        defer { listenerLock.unlock() }
        return _listener != nil && _listenerState == .ready
    }

    private let queue = DispatchQueue(label: "com.lantransfer.listen", qos: .userInitiated)
    private let deviceId: String

    /// 收到控制连接（已握手，purpose=transfer 或缺省）。
    var onControl: ((TcpConnection) -> Void)?
    /// 收到聊天控制连接（已握手，purpose=chat）。
    var onChat: ((TcpConnection) -> Void)?
    /// 收到数据连接（已握手，HELLO 带 transferId/fileId/chunkIndex）。
    var onData: ((TcpConnection) -> Void)?
    /// 监听失败回调（可选）。同样加锁，保证跨线程读写安全。
    private var _onError: ((String) -> Void)?
    var onError: ((String) -> Void)? {
        get {
            listenerLock.lock()
            defer { listenerLock.unlock() }
            return _onError
        }
        set {
            listenerLock.lock()
            _onError = newValue
            listenerLock.unlock()
        }
    }

    init(deviceId: String) {
        self.deviceId = deviceId
    }

    /// 启动监听，幂等：已有 listener 时直接返回。
    /// 失败后 handleListenerFailure 会把 listener 置 nil，因此本方法可被再次调用重建。
    func start(port: UInt16 = TCP_PORT) throws {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw FrameError.invalidFrame("非法 TCP 端口 \(port)")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwListener = try NWListener(using: parameters, on: nwPort)

        // 在锁内一次性完成「检查 + 占位」，避免与 stop()/失败回调竞态。
        listenerLock.lock()
        guard _listener == nil else {
            listenerLock.unlock()
            nwListener.cancel()
            return
        }
        _listener = nwListener
        _listenerState = .waiting
        listenerLock.unlock()

        nwListener.stateUpdateHandler = { [weak self, weak nwListener] state in
            guard let self else { return }
            switch state {
            case .ready:
                // 监听就绪。是否宣告由 AppState 的发现通道负责，这里不重复动作。
                self.updateState(.ready, for: nwListener)
            case .waiting(_):
                // 权限未决定 / 网络切换等瞬态，等待系统后续回调，不视为失败。
                self.updateState(.waiting, for: nwListener)
            case .failed(let error):
                self.handleListenerFailure(nwListener, error: error)
            case .cancelled:
                // 主动 stop() 导致的取消，属预期路径，不上报错误。
                self.updateState(.stopped, for: nwListener)
            @unknown default:
                break
            }
        }

        nwListener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let link = TcpConnection(connection: connection)
            link.startReading()
            Task {
                await self.handshake(link)
            }
        }

        nwListener.start(queue: queue)
    }

    /// 监听失败处理（运行在私有 queue）。
    /// 只处理「当前 listener」的失败：stop() 后的旧 listener 回调必须忽略，
    /// 否则会把刚重建的新 listener 误清空。清空后 start() 即可重建。
    private func handleListenerFailure(_ failedListener: NWListener?, error: Error) {
        listenerLock.lock()
        guard let failedListener, failedListener === _listener else {
            listenerLock.unlock()
            return
        }
        _listener = nil
        _listenerState = .failed
        let handler = _onError
        listenerLock.unlock()

        let message = error.localizedDescription
        handler?(message)
        NotificationCenter.default.post(
            name: .lanTransferServerDidFail,
            object: self,
            userInfo: [TcpServerNotificationKey.message: message]
        )
    }

    /// 只更新「当前 listener」的状态：旧 listener 的迟到回调不能覆盖新监听状态。
    private func updateState(_ newState: ListenerState, for listener: NWListener?) {
        listenerLock.lock()
        defer { listenerLock.unlock() }
        guard let listener, listener === _listener else { return }
        _listenerState = newState
    }

    private func handshake(_ link: TcpConnection) async {
        do {
            let envelope = try await link.reader.readFrame()
            guard envelope.type == .hello else {
                throw FrameError.invalidFrame("首帧必须为 HELLO")
            }
            let hello = try decodePayload(envelope, as: HelloPayload.self)
            guard hello.channel == .control || hello.channel == .data else {
                throw FrameError.invalidFrame("HELLO 缺少合法 channel")
            }
            // 回填到连接对象：接收侧 handleDataConnection / beginReceive 依赖
            // link.hello 取 channel、transferId、fileId、chunkIndex 与对端 deviceId。
            link.hello = hello
            // 回 HELLO_ACK。
            try await link.sendMessage(.helloAck, HelloAckPayload(ok: true))
            if hello.channel == .data {
                onData?(link)
            } else if hello.purpose == "chat" {
                onChat?(link)
            } else {
                onControl?(link)
            }
        } catch {
            try? await link.sendMessage(.helloAck, HelloAckPayload(ok: false, reason: error.localizedDescription))
            link.close()
        }
    }

    func stop() {
        listenerLock.lock()
        let current = _listener
        _listener = nil
        _listenerState = .stopped
        listenerLock.unlock()
        current?.cancel()
    }
}
