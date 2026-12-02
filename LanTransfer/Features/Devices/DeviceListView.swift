//
//  DeviceListView.swift
//  章鱼快传
//
//  设备列表、设备操作页与进行中任务概要。
//

import SwiftUI
import Foundation
import UniformTypeIdentifiers

/// 通用空状态视图（兼容 iOS 16，替代 iOS 17 的 ContentUnavailableView）。
/// 定义为 internal，供其他页面复用。
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}

/// 全应用统一广告标语，放在各页面底部。
struct PromoSloganView: View {
    var body: some View {
        Text("抖音：章鱼千宝盒")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .padding(.vertical, 4)
    }
}

/// 任务状态中文文案（internal，供传输页复用）。
func transferStatusText(_ status: TaskStatus) -> String {
    switch status {
    case .pending:     return "等待中"
    case .accepted:    return "已接受"
    case .transferring: return "传输中"
    case .verifying:   return "校验中"
    case .success:     return "已完成"
    case .failed:      return "失败"
    case .cancelled:   return "已取消"
    case .rejected:    return "已拒绝"
    }
}

struct DeviceListView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        NavigationStack {
            List {
                if !appState.activeTasks.isEmpty {
                    Section("进行中的传输") {
                        ForEach(appState.activeTasks) { task in
                            DeviceTaskRow(task: task)
                        }
                    }
                }

                Section("附近设备") {
                    if appState.devices.isEmpty {
                        EmptyStateView(
                            systemImage: "radio",
                            title: "未发现设备",
                            message: "请确保 iPhone 与对方在同一 WiFi、系统设置中已允许本应用的「本地网络」权限，然后点击右上角刷新"
                        )
                        .frame(maxWidth: .infinity)
                    } else {
                        ForEach(appState.devices) { device in
                            NavigationLink(value: device) {
                                DeviceRow(device: device)
                            }
                        }
                    }
                }

                Section {
                    PromoSloganView()
                }
            }
            .navigationTitle("设备")
            // 进入设备页自动重建发现通道：本地网络权限弹窗结束后无需用户手动点刷新。
            .onAppear { appState.refreshDevices() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.refreshDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .navigationDestination(for: Device.self) { device in
                DeviceDetailView(device: device)
            }
        }
    }
}

private struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.deviceType == .desktop ? "desktopcomputer" : "iphone")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 4) {
                Text(device.displayName)
                    .font(.headline)
                Text(device.ip)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Circle()
                .fill(device.online ? Color.green : Color.gray)
                .frame(width: 9, height: 9)
        }
        .padding(.vertical, 2)
    }
}

private struct DeviceTaskRow: View {
    @EnvironmentObject var appState: AppState
    let task: TransferTask

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: task.direction == .send ? "arrow.up.circle" : "arrow.down.circle")
                    .foregroundStyle(Color.accentColor)
                Text(task.currentFileName.isEmpty ? "准备传输" : task.currentFileName)
                    .lineLimit(1)
                Spacer()
                Text(transferStatusText(task.status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: task.progress)
            HStack {
                Text(task.peer.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") {
                    appState.cancelTask(task.id)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}

/// 文件/文件夹选择器宿主：@State 放在独立子视图内，避免因 Device 列表刷新
/// 导致 DeviceDetailView 重建时选择器状态被重置。
/// 真 iPhone 上系统文件导入组件的 completion 不回调，改走 UIKit 文档选择器 delegate。
private struct FileImportHostingView: View {
    @EnvironmentObject var appState: AppState
    let device: Device

    @State private var pickerKind: DocumentPickerHost.Kind? = nil
    /// 已选中但待用户二次确认的发送内容，避免"点了没反应"的主观感受。
    @State private var pendingSend: (urls: [URL], isFolder: Bool)? = nil
    @State private var showSendConfirm = false

    var body: some View {
        VStack(spacing: 12) {
            Button {
                pickerKind = .files
            } label: {
                Label("发送文件", systemImage: "doc.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button {
                pickerKind = .folder
            } label: {
                Label("发送文件夹", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Text("请在「最近项目」或 iCloud Drive、其他 App 的目录中选择文件；App 自身的「章鱼快传」目录是空的，不能用来发送文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("请选择一个有内容的文件夹发送。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .sheet(isPresented: Binding(
            get: { pickerKind != nil },
            set: { if !$0 { pickerKind = nil } }
        )) {
            if let kind = pickerKind {
                DocumentPickerHost(kind: kind) { urls in
                    pickerKind = nil
                    switch kind {
                    case .files:
                        // 过滤目录类型的条目：接收目录本身是空文件夹，用户常误选它。
                        var fileURLs: [URL] = []
                        var skippedDirectoryCount = 0
                        for url in urls {
                            var isDirectory: ObjCBool = false
                            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                            if exists && isDirectory.boolValue {
                                skippedDirectoryCount += 1
                                continue
                            }
                            fileURLs.append(url)
                        }
                        guard !fileURLs.isEmpty else {
                            if skippedDirectoryCount > 0 {
                                appState.reportFileImportFailure("选中的是文件夹，请改用「发送文件夹」；App 自身的「章鱼快传」目录是接收目录，通常为空，不能用它发文件")
                            } else {
                                appState.reportFileImportFailure("选择器未返回文件")
                            }
                            return
                        }
                        let selectedFiles = fileURLs
                        // 延后一拍再弹确认，避免与正在关闭的 sheet 冲突；pendingSend 先赋值。
                        Task { @MainActor in
                            pendingSend = (selectedFiles, false)
                            showSendConfirm = true
                        }
                    case .folder:
                        guard let folder = urls.first else {
                            appState.reportFileImportFailure("选择器未返回文件夹")
                            return
                        }
                        // 空文件夹（排除 .DS_Store 等系统隐藏文件）没有可发送内容。
                        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                        let visibleContents = contents.filter { !$0.hasPrefix(".") }
                        guard !visibleContents.isEmpty else {
                            appState.reportFileImportFailure("所选文件夹为空，没有可发送的内容；请选择一个有文件的文件夹")
                            return
                        }
                        let selectedFolder = folder
                        Task { @MainActor in
                            pendingSend = ([selectedFolder], true)
                            showSendConfirm = true
                        }
                    }
                } onCancel: {
                    pickerKind = nil
                }
            }
        }
        .alert("确认发送", isPresented: $showSendConfirm) {
            Button("取消", role: .cancel) {
                pendingSend = nil
            }
            Button("发送") {
                if let pending = pendingSend {
                    appState.sendFiles(pending.urls, to: currentDevice())
                }
                pendingSend = nil
            }
        } message: {
            if let pending = pendingSend {
                Text(confirmMessage(pending))
            } else {
                Text("确认发送")
            }
        }
    }

    /// 确认弹窗文案：让用户看清自己选了什么，消除"点了没反应"的主观感受。
    private func confirmMessage(_ pending: (urls: [URL], isFolder: Bool)) -> String {
        let deviceName = currentDevice().displayName
        if pending.isFolder {
            let name = pending.urls.first?.lastPathComponent ?? "文件夹"
            return "发送文件夹「\(name)」到「\(deviceName)」"
        }
        return "已选 \(pending.urls.count) 个文件，发送到「\(deviceName)」"
    }

    /// 选择器弹出期间注册表可能已刷新，发送时取最新 IP，避免连到过期地址。
    private func currentDevice() -> Device {
        appState.devices.first { $0.deviceId == device.deviceId } ?? device
    }
}

private struct DeviceDetailView: View {
    @EnvironmentObject var appState: AppState
    let device: Device

    @State private var showChat = false

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(systemName: device.deviceType == .desktop ? "desktopcomputer" : "iphone")
                    .font(.system(size: 52))
                    .foregroundStyle(Color.accentColor)
                Text(device.displayName)
                    .font(.title2)
                    .bold()
                Text("\(device.ip) · \(device.platform)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 24)

            VStack(spacing: 12) {
                FileImportHostingView(device: device)

                Button {
                    openChat()
                } label: {
                    Label("发消息", systemImage: "bubble.left")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 24)

            PromoSloganView()
                .padding(.horizontal, 24)

            Spacer()
        }
        .navigationTitle(device.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showChat) {
            ChatView(peerId: device.deviceId, peerName: device.displayName)
        }
    }

    private func openChat() {
        let convId = ChatManager.conversationId(appState.selfDeviceId, device.deviceId)
        appState.openConversation(convId, peerId: device.deviceId, peerName: device.displayName)
        showChat = true
    }
}
