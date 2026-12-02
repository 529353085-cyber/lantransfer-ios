//
//  ChatChannel.swift
//  章鱼快传
//
//  聊天连接管理：每条会话一条 purpose='chat' 的控制连接，复用 HELLO/信封帧。
//  与桌面 ChatChannel.ts / Android ChatManager 的聊天连接语义对齐：
//  连接建立后循环读 CHAT_MESSAGE / CHAT_IMAGE / CHAT_ACK / PONG。
//

import Foundation

@MainActor
final class ChatChannel {
    // cacheKey(peer) -> 连接。键包含 deviceId+ip+port：IP 变化（DHCP/重连）后旧连接
    // 自动失效，避免把发给 A 的消息送进旧的 B 连接导致错投。
    private var connections: [String: TcpConnection] = [:]
    private var selfDevice: Device

    /// 设置页改名后由 AppState 同步，保证聊天 HELLO.deviceName 用最新显示名。
    func updateSelfDevice(_ device: Device) { selfDevice = device }
    private let chatManager: ChatManager
    private let onIncomingImage: (ChatImagePayload) -> Void

    init(selfDevice: Device, chatManager: ChatManager, onIncomingImage: @escaping (ChatImagePayload) -> Void) {
        self.selfDevice = selfDevice
        self.chatManager = chatManager
        self.onIncomingImage = onIncomingImage
    }

    /// 处理被动接受的聊天连接（对端主动连入，purpose=chat）。
    /// 与主动连接共用读循环语义，但不放入 connections（避免与主动连接混淆）。
    func handleIncoming(_ link: TcpConnection) {
        // 被动连接不进入主动缓存：用一次性唯一 key，避免 readLoop 结束时
        // 误删同一 deviceId 的主动连接。
        let incomingKey = "incoming-\(UUID().uuidString)"
        Task { [weak self] in
            await self?.readLoop(link: link, cacheKey: incomingKey)
        }
    }

    /// 连接缓存键：deviceId + ip + tcpPort，IP 变化后旧连接不再命中。
    private func cacheKey(_ peer: Device) -> String {
        "\(peer.deviceId)|\(peer.ip)|\(peer.tcpPort > 0 ? peer.tcpPort : Int(TCP_PORT))"
    }

    /// 获取（或建立）到对端的聊天连接。
    private func connection(to peer: Device) async throws -> TcpConnection {
        let key = cacheKey(peer)
        if let existing = connections[key] {
            return existing
        }
        let link = try await connectTcp(
            host: peer.ip, port: UInt16(peer.tcpPort > 0 ? peer.tcpPort : Int(TCP_PORT)),
            channel: .control, purpose: "chat",
            deviceId: selfDevice.deviceId, deviceName: selfDevice.displayName,
            features: ["CHAT"]
        )
        connections[key] = link
        // 启动接收循环。
        Task { [weak self] in
            await self?.readLoop(link: link, cacheKey: key)
        }
        return link
    }

    private func readLoop(link: TcpConnection, cacheKey key: String) async {
        while true {
            do {
                let env = try await link.reader.readFrame()
                switch env.type {
                case .chatMessage:
                    if let payload = try? decodePayload(env, as: ChatMessagePayload.self) {
                        chatManager.receiveText(payload)
                        // 回 DELIVERED 回执。
                        try? await link.sendMessage(.chatAck, ChatAckPayload(
                            msgId: payload.msgId, state: "DELIVERED",
                            fromDeviceId: selfDevice.deviceId,
                            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
                        ))
                    }
                case .chatImage:
                    if let payload = try? decodePayload(env, as: ChatImagePayload.self) {
                        chatManager.receiveImageMeta(payload)
                        onIncomingImage(payload)
                        try? await link.sendMessage(.chatAck, ChatAckPayload(
                            msgId: payload.msgId, state: "DELIVERED",
                            fromDeviceId: selfDevice.deviceId,
                            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
                        ))
                    }
                case .chatAck:
                    if let ack = try? decodePayload(env, as: ChatAckPayload.self) {
                        chatManager.applyAck(msgId: ack.msgId, state: ack.state)
                    }
                case .ping:
                    try? await link.sendMessage(.pong, PingPayload(ts: Int64(Date().timeIntervalSince1970 * 1000)))
                default:
                    break
                }
            } catch {
                break
            }
        }
        // 仅在缓存里仍是这条连接时才清理，避免误删 IP 变化后新建的连接。
        if connections[key] === link {
            connections[key] = nil
        }
        link.close()
    }

    /// 发送文本消息（先落本地，再上线）。返回是否成功上线。
    @discardableResult
    func sendText(_ text: String, to peer: Device) async -> Bool {
        let payload = chatManager.makeTextMessage(text: text, to: peer.deviceId)
        chatManager.appendOutgoingText(payload)
        guard let link = try? await connection(to: peer) else { return false }
        do {
            try await link.sendMessage(.chatMessage, payload)
            return true
        } catch {
            return false
        }
    }

    /// 发送图片元数据（图片字节由 TransferManager 走文件传输通道）。返回是否成功上线。
    @discardableResult
    func sendImageMeta(_ payload: ChatImagePayload, to peer: Device) async -> Bool {
        guard let link = try? await connection(to: peer) else { return false }
        do {
            try await link.sendMessage(.chatImage, payload)
            return true
        } catch {
            return false
        }
    }

    /// 打开会话时发送 READ 回执。
    func sendReadAck(msgId: String, from peer: Device) async {
        guard let link = try? await connection(to: peer) else { return }
        try? await link.sendMessage(.chatAck, ChatAckPayload(
            msgId: msgId, state: "READ", fromDeviceId: selfDevice.deviceId,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
        ))
    }

    /// 打开会话时对该会话全部未读消息批量发 READ 回执。
    func sendReadAckForConversation(id: String, to peer: Device) async {
        guard let link = try? await connection(to: peer) else { return }
        let unreadIds = await chatManager.unreadMessageIds(in: id)
        for msgId in unreadIds {
            try? await link.sendMessage(.chatAck, ChatAckPayload(
                msgId: msgId, state: "READ", fromDeviceId: selfDevice.deviceId,
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            ))
        }
    }

    func closeAll() {
        connections.values.forEach { $0.close() }
        connections.removeAll()
    }
}
