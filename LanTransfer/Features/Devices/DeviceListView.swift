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
    /// 转发 App 内已接收文件的 App 内选择器（不依赖系统文件 App，规避真机点「打开」无回调）。
    @State private var showReceived = false

    var body: some View {
        VStack(spacing: 12) {
            Button { pickerKind = .files } label: {
                Label("发送文件", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button { pickerKind = .folder } label: {
                Label("发送文件夹", systemImage: "folder.badge.plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            // Bug3：转发 App 沙盒内已接收的文件，不依赖系统文件 App。
            Button { showReceived = true } label: {
                Label("从已接收文件选择发送", systemImage: "tray.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Text("可选择「最近项目」/ iCloud Drive / 其他 App，也可选择「我的 iPhone → 章鱼快传」中已接收的文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        // Bug1：去掉二次确认。旧实现在 sheet dismiss 的同一视图上 250ms 后弹 alert，
        // SwiftUI presentation 状态机竞态会静默丢弃该 alert，表现为「点打开没反应」。
        // 选择后直接 sendFiles；失败 notice 走 ContentView.swift 全局 alert，无此竞态。
        .sheet(isPresented: Binding(get: { pickerKind != nil }, set: { if !$0 { pickerKind = nil } })) {
            if let kind = pickerKind {
                DocumentPickerHost(kind: kind) { urls in
                    pickerKind = nil
                    guard !urls.isEmpty else { appState.reportFileImportFailure("选择器未返回文件"); return }
                    appState.sendFiles(urls, to: currentDevice())
                } onCancel: { pickerKind = nil }
            }
        }
        .sheet(isPresented: $showReceived) {
            ReceivedFilePickerView(device: currentDevice())
        }
    }

    /// 选择器弹出期间注册表可能已刷新，发送时取最新 IP，避免连到过期地址。
    private func currentDevice() -> Device {
        appState.devices.first { $0.deviceId == device.deviceId } ?? device
    }
}

// MARK: - App 内「已接收文件」选择器（转发沙盒内文件）

/// 直接列出 App Documents（文件App 中的「章鱼快传」）里的已接收文件，多选后直接发送。
/// 系统 UIDocumentPicker 点「打开」在真机上存在不回调的情况，故转发已接收件走此入口；
/// 选出的 URL 是 App 沙盒内普通文件（非 security-scoped），TransferManager 可正常读取。
private struct ReceivedFilePickerView: View {
    @EnvironmentObject var appState: AppState
    let device: Device
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var selected: Set<String> = []

    var body: some View {
        NavigationStack {
            List(files, id: \.path) { url in
                HStack {
                    Image(systemName: url.hasDirectoryPath ? "folder" : "doc")
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    if selected.contains(url.path) {
                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if selected.contains(url.path) {
                        selected.remove(url.path)
                    } else {
                        selected.insert(url.path)
                    }
                }
            }
            .navigationTitle("已接收文件")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送\(selected.isEmpty ? "" : "(\(selected.count))")") {
                        let picked = files.filter { selected.contains($0.path) }
                        dismiss()
                        appState.sendFiles(picked, to: device)
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear {
                let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let all = (try? FileManager.default.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                files = all.sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
            }
        }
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
