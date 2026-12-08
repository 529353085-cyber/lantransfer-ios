//
//  AppState.swift
//  章鱼快传
//
//  全局界面状态容器 + 依赖装配。所有视图通过 @EnvironmentObject 读取状态、调用动作。
//  这里把 Core 层（发现/传输/聊天/存储）与视图绑定起来。
//

import SwiftUI
import Combine
import Network
import UniformTypeIdentifiers
import CryptoKit

@MainActor
final class AppState: ObservableObject {
    // MARK: - 视图状态
    @Published var devices: [Device] = []
    @Published var tasks: [TransferTask] = []
    @Published var records: [TransferRecord] = []
    @Published var incoming: IncomingRequest? = nil
    @Published var notice: CompleteNotice? = nil
    @Published var settings: Settings = Settings()
    @Published var selfDeviceName: String = "我的 iPhone" {
        didSet { applyAlias() }
    }
    @Published var isDiscovering: Bool = false

    /// 系统「文件」App 打开失败时的兜底提示；原路径保留供“预览文件”使用。
    @Published var folderOpenFailedPath: String? = nil

    /// 「所在文件夹」请求：由 ContentView 的 UIDocumentPickerViewController 响应。
    /// 必须是 security-scoped URL（bookmark 解析结果），裸沙盒路径会被 directoryURL 静默忽略。
    @Published var folderPickerRequest: URL? = nil

    /// 没有可定位的 scoped 根时，展示相对路径提示（文件App → 我的iPhone → 章鱼快传 → …）。
    @Published var folderLocationHint: String? = nil

    /// 用户设置的接收根目录（security-scoped bookmark 解析结果）；nil 表示用 App Documents。
    @Published var resolvedSaveRoot: URL? = nil
    /// 持有 scoped 访问直到 App 结束，避免 bookmark 解析后权限失效。
    private var resolvedSaveRootAccess: URL? = nil

    /// 仅进行中的任务；终态任务由 TransferManager 延迟清理，避免设备页/传输页常驻。
    var activeTasks: [TransferTask] {
        tasks.filter { task in
            switch task.status {
            case .pending, .accepted, .transferring, .verifying: return true
            case .success, .failed, .cancelled, .rejected: return false
            }
        }
    }

    @Published var conversations: [ConversationSummary] = []
    @Published var chatMessages: [ChatMessage] = []
    @Published var activeConversationId: String? = nil
    /// 全局未读消息数（所有会话中非本人发出且未 READ 的消息），用于聊天 tab 红点。
    /// 直接由 ChatManager.totalUnreadCount 计算，不依赖 activeConversationId，
    /// 避免离开会话后 activeConversationId 陈旧导致漏计。
    @Published var totalUnreadCount: Int = 0

    /// 本机设备 id（稳定持久化）。
    let selfDeviceId: String
    private var selfDevice: Device

    // MARK: - Core 依赖
    private let registry: DeviceRegistry
    private let discovery: DiscoveryManager
    private let recordStore: TransferRecordStore
    private let settingsStore: SettingsStore
    private let chatManager: ChatManager
    private let transferManager: TransferManager
    private let chatChannel: ChatChannel
    private var cancellables = Set<AnyCancellable>()
    /// 持有文档预览控制器：若只用局部 let，presentOpenInMenu 返回后控制器会被释放，预览立刻消失。
    private var documentInteractionController: UIDocumentInteractionController?
    private var probeTimer: Timer?
    private var isProbing = false

    /// TCP 监听重建串行化：同一时刻只允许一个重建任务，避免并发 stop/start 端口冲突。
    private var isRebuildingServer = false
    /// 首次启动还没有旧 listener 占用端口，无需等待释放；后续重建必须先等端口释放。
    private var hasStartedServerOnce = false
    /// 异步 error48 静默重建的总轮次上限，防止 .failed→重建→再 .failed 形成死循环。
    private var silentRebuildRounds = 0

    init() {
        // 设备 id 持久化到 UserDefaults，保证重启后不变（会话/记录关联稳定）。
        let defaults = UserDefaults.standard
        let storedId = defaults.string(forKey: "lantransfer.deviceId")
        let id = storedId ?? UUID().uuidString
        if storedId == nil { defaults.set(id, forKey: "lantransfer.deviceId") }
        self.selfDeviceId = id

        // 别名优先级：设置页 Settings.deviceAlias > UserDefaults 兼容值 > 系统设备名。
        // 旧实现只读 UserDefaults，导致设置页改的别名从未进广播。
        let initialStore = SettingsStore()
        self.settingsStore = initialStore
        let initialSettings = initialStore.settings
        self.settings = initialSettings
        let storedAlias = defaults.string(forKey: "lantransfer.alias") ?? ""
        let configuredAlias = initialSettings.deviceAlias
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = configuredAlias.isEmpty ? storedAlias : configuredAlias
        let name = alias.isEmpty ? UIDevice.current.name : alias
        // 注意：Device 成员初始化器参数必须按存储属性声明顺序排列
        // （deviceId, deviceName, deviceType, ip, tcpPort, platform, lastSeen, online, alias），
        // alias 是最后一个属性，必须放末尾，否则 Swift 报 "argument 'alias' must precede ..."。
        let device = Device(
            deviceId: id, deviceName: name, deviceType: .mobile,
            ip: AppState.localIPv4() ?? "", platform: "iOS", alias: alias
        )
        self.selfDevice = device
        self.selfDeviceName = name

        // 解析接收根目录 bookmark（security-scoped）；失败静默回退 App Documents。
        let resolved = Self.resolveSaveRoot(from: initialSettings)
        self.resolvedSaveRoot = resolved.root
        self.resolvedSaveRootAccess = resolved.access

        self.registry = DeviceRegistry()
        self.discovery = DiscoveryManager(selfDevice: device, registry: registry)
        self.recordStore = TransferRecordStore()

        let chatStore = ChatMessageStore()
        self.chatManager = ChatManager(selfId: id, selfName: name, store: chatStore)

        let records = recordStore
        let st = settingsStore
        self.transferManager = TransferManager(
            selfDevice: device, registry: registry,
            settings: { st.settings }, recordStore: records, chatManager: chatManager
        )
        self.chatChannel = ChatChannel(
            selfDevice: device, chatManager: chatManager,
            onIncomingImage: { _ in /* 图片字节由聊天图片传输静默接收 */ }
        )

        bindCore()
        startServices()
    }

    // MARK: - 绑定 Core 状态到视图

    private func bindCore() {
        registry.$devices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.devices = $0 }
            .store(in: &cancellables)

        transferManager.$tasks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.tasks = $0 }
            .store(in: &cancellables)

        transferManager.$incoming
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.incoming = $0 }
            .store(in: &cancellables)

        transferManager.$notice
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.notice = $0 }
            .store(in: &cancellables)

        // 接收侧写记录后即时刷新（TransferRecordStore 无 Combine publisher）：
        // 否则当前会话收到的记录不进入 appState.records，「记录」页搜不到，
        // 必须重启 App 或再发送一次才出现。
        transferManager.onRecordAdded = { [weak self] in
            guard let self else { return }
            self.records = self.recordStore.all
        }

        // 接收根目录：用用户 bookmark 解析出的 scoped URL，nil 时 TransferManager 回退 Documents。
        transferManager.saveRootProvider = { [weak self] in self?.resolvedSaveRoot }

        chatManager.$conversations
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.conversations = $0 }
            .store(in: &cancellables)

        chatManager.$messages
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.chatMessages = $0.values.flatMap { $0 }
                // 未读总数直接取 ChatManager 的独立计算属性，不依赖 activeConversationId，
                // 避免离开会话后 id 陈旧导致 tab 红点漏计。
                self?.totalUnreadCount = self?.chatManager.totalUnreadCount ?? 0
            }
            .store(in: &cancellables)

        settingsStore.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.settings = $0 }
            .store(in: &cancellables)

        // TcpServer 在私有 queue 上上报监听失败（含本地网络权限未决定的情况），
        // 必须切回 MainActor 所在的主队列再更新 @Published notice。
        NotificationCenter.default.publisher(for: .lanTransferServerDidFail)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                let detail = note.userInfo?[TcpServerNotificationKey.message] as? String ?? "未知错误"
                if Self.isAddressInUse(detail) {
                    // 真机 error48 走异步 .failed：handleListenerFailure 已置 _listener=nil、isReady=false。
                    // 不弹窗，交给有界静默重建；有上限避免 .failed→重建→再 .failed 无限循环。
                    self?.silentRebuildServer()
                } else {
                    self?.showServerFailure(detail)
                }
            }
            .store(in: &cancellables)
    }

    private func startServices() {
        registry.start()
        // 聊天连接入口：接收端 purpose=chat 的连接交给 ChatChannel。
        transferManager.onChatConnection = { [weak self] link in
            self?.chatChannel.handleIncoming(link)
        }
        ensureServerListening()
        // TCP 监听就绪后再对外宣告，避免对端发现后立刻建连被拒。
        // 首次启动即处于「本地网络权限未决定」状态；授权弹窗结束后由
        // handleAppActive() / refreshDevices() 同时重建发现通道和 TCP 监听。
        discovery.start()
        isDiscovering = true
        scheduleEarlyDiscoveryRetries()
        startLivenessProbe()
        records = recordStore.all
        for device in registry.devices {
            chatManager.registerPeer(id: device.deviceId, name: device.displayName)
        }
    }

    /// 确保 TCP 45211 监听可用。幂等：监听已 ready 时直接返回，
    /// 不再无谓 stop/start——NWListener.cancel() 异步释放端口，立刻重建会触发
    /// NWError 48（Address already in use）并导致监听彻底起不来。
    /// 确需重建时先 stop，等端口释放后再 start；error 48 静默延迟重试，
    /// 只有最终仍失败才提示用户。NWListener.cancel() 不影响已建立的连接。
    private func ensureServerListening() {
        guard !transferManager.isServerReady else { return }
        guard !isRebuildingServer else { return }
        isRebuildingServer = true
        let needsPortReleaseDelay = hasStartedServerOnce

        // 局部函数集中处理停止与启动，保持既有 QA 契约。
        func rebuild(attempt: Int, waitForPortRelease: Bool) async {
            transferManager.stopServer()
            hasStartedServerOnce = true
            if waitForPortRelease {
                // cancel() 到端口真正释放之间存在异步窗口，0.4s 足以避开 error 48。
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            do {
                try transferManager.startServer { [weak self] link in
                    self?.chatChannel.handleIncoming(link)
                }
                // P2：等状态真正到 .ready 再清锁，避免 .waiting 窗口内被下一次刷新重复 stop/start。
                await waitForServerReady()
                if transferManager.isServerReady { silentRebuildRounds = 0 }
            } catch {
                let detail = error.localizedDescription
                if Self.isAddressInUse(detail) && attempt < 2 {
                    // 端口仍被占用属瞬时状态，不再弹窗干扰用户，静默延后重试。
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    await rebuild(attempt: attempt + 1, waitForPortRelease: true)
                    return
                }
                showServerFailure(detail)
            }
        }

        Task { @MainActor [weak self] in
            await rebuild(attempt: 0, waitForPortRelease: needsPortReleaseDelay)
            self?.isRebuildingServer = false
        }
    }

    /// 识别端口占用错误：Network.framework 的本地化文案可能是英文或中文。
    private static func isAddressInUse(_ detail: String) -> Bool {
        detail.contains("error 48")
            || detail.localizedCaseInsensitiveContains("address already in use")
            || detail.contains("地址已被使用")
    }

    /// 统一的接收服务失败提示（同步 start 抛错与非 error48 的异步 .failed 共用）。
    private func showServerFailure(_ detail: String) {
        notice = CompleteNotice(
            transferId: newId(),
            title: "接收服务启动失败",
            message: "接收服务暂时无法启动（\(detail)），下拉刷新设备列表重试。",
            success: false
        )
    }

    /// 异步 .failed(error48) 的有界静默重建：不弹窗，最多 3 轮、每轮 3 次尝试。
    /// handleListenerFailure 已清空 listener，因此 start() 可重新占位。
    private func silentRebuildServer() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            // 与 ensureServerListening 串行化：有界等当前重建结束（最多 2s）。
            // 不能无条件 guard 返回，否则重建窗口内到达的 .failed 会被吞掉。
            for _ in 0..<20 where self.isRebuildingServer {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !self.isRebuildingServer else { return }
            // 总轮次上限：防止 .failed → 重建 → 再 .failed 形成死循环。
            guard self.silentRebuildRounds < 3 else { return }
            self.silentRebuildRounds += 1
            self.isRebuildingServer = true
            defer { self.isRebuildingServer = false }

            for attempt in 0..<3 {
                _ = attempt
                // 等端口释放，带退避；error48 是瞬态，不需要打扰用户。
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.transferManager.stopServer()
                do {
                    try self.transferManager.startServer { [weak self] link in
                        self?.chatChannel.handleIncoming(link)
                    }
                    await self.waitForServerReady()
                    if self.transferManager.isServerReady {
                        self.silentRebuildRounds = 0
                    }
                    return
                } catch {
                    // 静默重试；最终失败也不弹窗，交给用户下次进页面/下拉刷新再试。
                }
            }
        }
    }

    /// 有界等待监听状态从 .waiting 变为 .ready（P2：避免过早清锁引发重复 stop/start）。
    private func waitForServerReady() async {
        for _ in 0..<5 {
            if transferManager.isServerReady { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - 设备 / 传输动作

    /// 视图层 fileImporter 拿到 URL 后回调，发起发送。
    func sendFiles(_ urls: [URL], to device: Device) {
        // 视图传入的 Device 可能是切 WiFi 前的旧 IP 快照：发送前从 registry 取最新值，
        // 与聊天 peerDevice(for:) 保持一致；registry 取不到时才回退到传入值。
        let target = registry.get(device.deviceId) ?? device
        print("[章鱼快传] sendFiles urls=\(urls.count) ip=\(target.ip)")
        guard !target.ip.isEmpty else {
            sendFailure("对方设备不在线，请到设备页刷新后重试")
            return
        }
        chatManager.registerPeer(id: target.deviceId, name: target.displayName)
        Task {
            await transferManager.send(urls: urls, to: target)
            records = recordStore.all
        }
    }

    private func sendFailure(_ message: String) {
        notice = CompleteNotice(
            transferId: newId(), title: "发送失败", message: message, success: false
        )
    }

    func acceptIncoming(_ accept: Bool) {
        transferManager.acceptIncoming(accept)
    }

    func cancelTask(_ taskId: String) {
        transferManager.cancelTask(taskId)
    }

    func deleteRecords(_ ids: Set<String>) {
        recordStore.delete(ids: ids)
        records = recordStore.all
    }

    func openFile(_ path: String) {
        guard !path.isEmpty else { return }
        // iOS 沙盒内文件用系统分享/预览打开。
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return }
        let vc = UIApplication.shared.firstKeyWindow?.rootViewController?.topMostViewController
        let interaction = UIDocumentInteractionController(url: url)
        interaction.delegate = DocumentInteractionDelegate.shared
        documentInteractionController = interaction
        if let view = vc?.view {
            interaction.presentOpenInMenu(from: CGRect(x: 0, y: 0, width: 1, height: 1), in: view, animated: true)
        }
    }

    /// 传输记录「打开」入口：普通文件定位到所在目录，文件夹整包直接打开该文件夹。
    /// App 已开启 UIFileSharingEnabled，Documents 目录在「文件」→「我的 iPhone」→「章鱼快传」可见。
    func openContainingFolder(_ path: String, mime: String = "") {
        guard !path.isEmpty else { return }
        let fileURL = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        let openItself = mime == "application/x-lantransfer-folder" || (exists && isDirectory.boolValue)
        let targetURL = openItself ? fileURL : fileURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            folderOpenFailedPath = path
            return
        }
        let root = resolvedSaveRoot ?? Self.documentsRoot()
        let relative = Self.relativePath(from: root, to: targetURL)

        if let scopedRoot = resolvedSaveRoot {
            // 只有 security-scoped URL 才能让 UIDocumentPicker.directoryURL 生效
            // （Apple 开发者论坛 thread 718369：裸路径被静默忽略）。
            folderPickerRequest = scopedRoot.appendingPathComponent(relative, isDirectory: true)
            folderLocationHint = nil
        } else {
            // 未配置保存目录：不假装能精确定位，明确给出相对路径提示。
            folderLocationHint = "文件App → 我的iPhone → 章鱼快传"
                + (relative.isEmpty ? "" : " → \(relative)")
            folderOpenFailedPath = path
        }
    }

    func refreshDevices() {
        // 重建 Bonjour 发布/浏览与 UDP 监听，并立刻广播一次宣告；
        // 同时重建 TCP 监听——此前只重建发现通道，监听失败后对端始终连不上。
        // 用户在系统「本地网络」弹窗点允许后再点刷新即可恢复发现与接收。
        refreshLocalIp()
        discovery.refresh()
        ensureServerListening()
        isDiscovering = true
    }

    /// 文件选择器失败提示（供 FileImportHostingView 调用，避免 .failure 分支静默 break）。
    func reportFileImportFailure(_ message: String) {
        sendFailure("选择文件失败：\(message)")
    }

    /// 记录页 onAppear 兜底重载：接收/发送路径均有回调刷新，这里再兜一次底。
    func reloadRecords() {
        records = recordStore.all
    }

    /// 本地网络权限弹窗消失时，不同 iOS 版本并不保证触发 scenePhase 变化。
    /// 首次启动做两次有界延迟重建，覆盖用户点「允许」的时间窗；
    /// 之后还有 scenePhase 回前台与 ContentView.onAppear 两条触发路径。
    private func scheduleEarlyDiscoveryRetries() {
        // 权限弹窗可能晚于 6 秒才点「允许」，延长有界重建窗口覆盖这一情况。
        for delay in [2.0, 6.0, 12.0, 20.0, 30.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                self?.refreshLocalIp()
                self?.discovery.restart()
                // 权限弹窗点「允许」后 TCP 监听也需重建，否则任何端连 iOS 都超时。
                self?.ensureServerListening()
            }
        }
    }

    // MARK: - 在线状态保活

    /// 每 2 秒对超过 2 秒未收到宣告的设备做一次 TCP 连接探测。
    /// 只要对端 TCP 45211 可连就续期，避免发现通道偶发丢包导致列表清空。
    private func startLivenessProbe() {
        probeTimer?.invalidate()
        probeTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.probeStaleDevices()
            }
        }
    }

    private func probeStaleDevices() async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let stale = devices.filter { now - $0.lastSeen > 2000 && !$0.ip.isEmpty }
        guard !stale.isEmpty else { return }
        // 并发探测：原先串行等待每台设备最多 1s，N 台叠加可达 N 秒，
        // 期间 6s 过期清理会反复把刚发现的设备从列表移除。
        await withTaskGroup(of: (String, Bool).self) { group in
            for device in stale {
                // 只捕获 Sendable 值，避免把非 Sendable 的 Device 结构体跨 Task 边界传递。
                let deviceId = device.deviceId
                let host = device.ip
                let port = device.tcpPort
                group.addTask {
                    (deviceId, await self.probeTcp(host: host, port: port))
                }
            }
            for await (deviceId, alive) in group where alive {
                // 只做续期，不标记离线：离线判定统一交给 DeviceRegistry.sweepExpired。
                registry.touch(deviceId)
            }
        }
    }

    private func probeTcp(host: String, port: Int) async -> Bool {
        let resolvedPort = port > 0 ? port : Int(TCP_PORT)
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(truncatingIfNeeded: resolvedPort)) else { return false }
        let connection = NWConnection(
            host: NWEndpoint.Host(host), port: nwPort, using: .tcp
        )
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.lantransfer.probe", qos: .utility)
            let lock = NSLock()
            var finished = false
            let complete: (Bool) -> Void = { result in
                lock.lock()
                guard !finished else { lock.unlock(); return }
                finished = true
                lock.unlock()
                continuation.resume(returning: result)
                connection.cancel()
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: complete(true)
                case .failed, .cancelled: complete(false)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.0) { complete(false) }
        }
    }

    /// App 回到前台（含本地网络权限弹窗结束）时重建发现通道。
    /// iOS 14+ 权限从「未决定」变为「允许」后，之前创建的 NetServiceBrowser /
    /// NetService / NWListener 不会自动恢复，必须重新创建，否则永久搜不到设备。
    func handleAppActive() {
        refreshLocalIp()
        discovery.restart()
        // 回前台是权限授权后的主要恢复路径，监听也必须一并重建。
        ensureServerListening()
        isDiscovering = true
        for device in registry.devices {
            chatManager.registerPeer(id: device.deviceId, name: device.displayName)
        }
    }

    func updateSettings(_ s: Settings) {
        settingsStore.update(s)
        settings = s

        // 别名即时生效：同步本机设备 + 发现宣告 + 各 Core 的 HELLO 显示名。
        let alias = s.deviceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = alias.isEmpty ? UIDevice.current.name : alias
        selfDeviceName = displayName          // didSet -> applyAlias() 写 UserDefaults 兼容值
        selfDevice.deviceName = displayName
        selfDevice.alias = alias
        discovery.updateSelfDevice(selfDevice)
        transferManager.updateSelfDevice(selfDevice)
        chatChannel.updateSelfDevice(selfDevice)

        // 保存目录 bookmark 即时生效：释放旧作用域，解析新 bookmark。
        resolvedSaveRootAccess?.stopAccessingSecurityScopedResource()
        resolvedSaveRootAccess = nil
        let resolved = Self.resolveSaveRoot(from: s)
        resolvedSaveRoot = resolved.root
        resolvedSaveRootAccess = resolved.access
    }

    private func applyAlias() {
        UserDefaults.standard.set(selfDeviceName, forKey: "lantransfer.alias")
    }

    /// 解析接收目录 bookmark；无论是否 security-scoped 都返回有效 root。
    /// 设置页生成的 bookmark 指向 App 沙盒 Documents 子目录（options: []，非 scoped），
    /// 对这类 URL 调用 startAccessingSecurityScopedResource() 必返 false。
    /// 旧实现在此 return (nil,nil)，导致 resolvedSaveRoot 永远为 nil、接收永远落 Documents 根。
    /// 修法：root 恒返回解析出的 URL；仅当确实取得 scoped 访问时才返回可 stop 的 URL，
    /// 以保证 start/stop 严格配对（非 scoped 时 access 为 nil，不做无谓 stop）。
    private static func resolveSaveRoot(from settings: Settings) -> (root: URL?, access: URL?) {
        guard let data = settings.saveDirBookmark else { return (nil, nil) }
        var stale = false
        // iOS 解析只需 .withoutUI；macOS 专有的安全作用域选项在 iOS 不可用。
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else { return (nil, nil) }
        let scoped = url.startAccessingSecurityScopedResource()
        // stale 时仍返回当前 URL；新 bookmark 由设置页重选或下次保存时刷新。
        // 沙盒内目录无需 scope，scoped=false 时 root 仍有效，仅 access 置 nil。
        return (url, scoped ? url : nil)
    }

    private static func documentsRoot() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// target 相对 root 的路径（root 自身返回空串）。
    private static func relativePath(from root: URL, to target: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let targetPath = target.standardizedFileURL.path
        guard targetPath.hasPrefix(rootPath + "/") else { return "" }
        return String(targetPath.dropFirst(rootPath.count + 1))
    }

    // MARK: - 聊天动作

    func openConversation(_ id: String, peerId: String, peerName: String) {
        activeConversationId = id
        chatManager.registerPeer(id: peerId, name: peerName)
        chatManager.openConversation(id: id, peerName: peerName)
        // 对端设备对象（用于建连）。
        let peer = registry.get(peerId) ?? Device(
            deviceId: peerId, deviceName: peerName, deviceType: .mobile,
            ip: "", platform: "unknown"
        )
        if !peer.ip.isEmpty {
            Task { await chatChannel.sendReadAckForConversation(id: id, to: peer) }
        }
    }

    /// 离开聊天页：清空活动会话并重建会话汇总。
    /// 关键：activeConversationId 陈旧会让 ChatManager.rebuildConversations 把该会话
    /// unread 强制算 0，导致离开会话后新消息漏计红点；置 nil 后恢复正常计数。
    func closeConversation() {
        activeConversationId = nil
        chatManager.closeConversation()
    }

    func sendText(_ text: String) {
        guard let peerId = activePeerId(), let peer = peerDevice(for: peerId) else {
            sendFailure("对方设备不在线或未发现，请到设备页刷新后重试")
            return
        }
        Task {
            let sent = await chatChannel.sendText(text, to: peer)
            if !sent { sendFailure("消息未能送达，请确认对方在线后重试") }
        }
    }

    func sendImage(_ url: URL) {
        guard let peerId = activePeerId(), let peer = peerDevice(for: peerId) else {
            sendFailure("对方设备不在线或未发现，请到设备页刷新后重试")
            return
        }
        Task {
            guard let data = try? Data(contentsOf: url),
                  let imageHash = try? SHA256.hash(data: data).hexString else { return }
            let name = url.lastPathComponent
            let mime = url.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
            let transferId = newId()
            let built = chatManager.makeImageMessage(
                imagePath: url.path, name: name, size: Int64(data.count),
                sha256: imageHash, mime: mime, to: peerId, transferId: transferId
            )
            chatManager.appendOutgoingImage(built.message)
            // 图片字节走文件传输通道（聊天图片 silent accept）；先上线元数据。
            await chatChannel.sendImageMeta(built.payload, to: peer)
            await transferManager.send(
                urls: [url], to: peer, category: .chatImage,
                chatMsgId: built.payload.msgId, forcedTransferId: transferId
            )
        }
    }

    func loadMessages(for id: String) {
        // ChatManager 已在内部维护全量消息；这里触发会话重建。
        chatManager.openConversation(id: id, peerName: chatManager.conversations.first(where: { $0.conversationId == id })?.peerName ?? "")
    }

    private func activePeerId() -> String? {
        guard let id = activeConversationId else { return nil }
        let parts = id.split(separator: "|").map(String.init)
        return parts.first { $0 != selfDeviceId }
    }

    private func peerDevice(for peerId: String) -> Device? {
        if let device = registry.get(peerId), !device.ip.isEmpty { return device }
        return nil
    }

    // MARK: - 工具

    private static func localIPv4() -> String? {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            if flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
               let sockaddrPtr = current.pointee.ifa_addr,
               sockaddrPtr.pointee.sa_family == UInt8(AF_INET) {
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                // 关键修复：inet_ntop(AF_INET, ...) 的参数必须指向 4 字节的 in_addr。
                // 旧代码传的是整个 sockaddr（16 字节），实际读取的前 4 字节为
                // [sa_len=16, sa_family=2, sin_port 高 8 位, sin_port 低 8 位]，
                // 恒定得到 16.2.0.0 —— 电脑端按此地址连 45211 必然超时。
                let ip = sockaddrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin -> String? in
                    var sinAddr = sin.pointee.sin_addr
                    guard inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
                    return String(cString: buffer)
                }
                if let ip, !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), ip != "0.0.0.0" {
                    addresses.append(ip)
                }
            }
            ptr = current.pointee.ifa_next
        }
        return addresses.first { $0.hasPrefix("192.168.") }
            ?? addresses.first { $0.hasPrefix("10.") }
            ?? addresses.first { $0.hasPrefix("172.") }
            ?? addresses.first
    }

    /// WiFi 切换 / 重连后本机 IP 可能变化，刷新并重建发现通道，
    /// 否则 mDNS TXT 与 UDP 宣告会持续广播旧地址。
    private func refreshLocalIp() {
        guard let ip = Self.localIPv4(), Self.isPublishableLanIp(ip) else {
            // 网卡瞬断等极端情况下解析可能为 nil：绝不继续对外宣告回环 / 零地址。
            // 当前 IP 仍有效则保留（上一次已知可达地址）；否则清空为「待刷新」状态，
            // 等下次解析到有效 LAN 地址再重新发布。
            guard !Self.isPublishableLanIp(selfDevice.ip) else { return }
            selfDevice.ip = ""
            discovery.updateSelfDevice(selfDevice)
            discovery.restart()
            return
        }
        guard ip != selfDevice.ip else { return }
        selfDevice.ip = ip
        discovery.updateSelfDevice(selfDevice)
        discovery.restart()
    }

    /// 只允许可跨设备路由的 IPv4 进入 mDNS TXT / UDP 宣告。
    private static func isPublishableLanIp(_ ip: String) -> Bool {
        !ip.isEmpty && ip != "0.0.0.0" && !ip.hasPrefix("127.")
            && !ip.hasPrefix("169.254.") && !ip.contains(":")
    }
}

// MARK: - UIKit 辅助

private extension UIApplication {
    var firstKeyWindow: UIWindow? {
        connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}

private extension UIViewController {
    var topMostViewController: UIViewController {
        if let presented = presentedViewController { return presented.topMostViewController }
        if let nav = self as? UINavigationController { return nav.visibleViewController?.topMostViewController ?? self }
        if let tab = self as? UITabBarController { return tab.selectedViewController?.topMostViewController ?? self }
        return self
    }
}

private final class DocumentInteractionDelegate: NSObject, UIDocumentInteractionControllerDelegate {
    static let shared = DocumentInteractionDelegate()
}
