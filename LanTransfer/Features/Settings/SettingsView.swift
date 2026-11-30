//
//  SettingsView.swift
//  章鱼快传
//
//  应用设置：别名、传输参数、聊天选项与保存位置说明。
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    @State private var draft: Settings = Settings()
    @State private var showSaved = false
    @State private var showSaveDirPicker = false

    private let chunkOptions = [1, 2, 4, 8, 16]

    var body: some View {
        NavigationStack {
            Form {
                Section("设备") {
                    TextField("设备别名", text: $draft.deviceAlias)
                        .onSubmit { hideKeyboard() }
                    Text("对方设备列表中将显示此别名；点「保存设置」后立即生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("传输") {
                    Picker("分块大小", selection: $draft.chunkSizeMB) {
                        ForEach(chunkOptions, id: \.self) { size in
                            Text("\(size) MB").tag(size)
                        }
                    }

                    Stepper("并发数：\(draft.concurrency)",
                            value: $draft.concurrency,
                            in: MIN_CONCURRENCY...MAX_CONCURRENCY)

                    TextField("限速（KB/s，0 表示不限速）",
                              value: $draft.speedLimitKBps,
                              format: .number)
                        .keyboardType(.numberPad)
                        // 数字键盘没有 return 键，必须用键盘工具栏提供「完成」出口。
                        .toolbar {
                            ToolbarItem(placement: .keyboard) {
                                Button("完成") { hideKeyboard() }
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                }

                Section("聊天") {
                    Toggle("自动接收图片", isOn: $draft.chatAutoAcceptImages)
                }

                Section("保存位置") {
                    Text("接收文件保存在此目录；未选择时使用 App Documents。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !draft.saveDirDisplayName.isEmpty {
                        HStack {
                            Image(systemName: "folder.fill")
                            Text(draft.saveDirDisplayName)
                            Spacer()
                            Button("恢复默认") {
                                draft.saveDirBookmark = nil
                                draft.saveDirDisplayName = ""
                                appState.updateSettings(draft)
                            }
                            .font(.caption)
                        }
                    } else {
                        Text("当前：默认（App Documents）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("选择保存目录") { showSaveDirPicker = true }
                }

                Section {
                    Button("保存设置") {
                        appState.updateSettings(draft)
                        showSaved = true
                    }
                    .frame(maxWidth: .infinity)
                }

                Section {
                    PromoSloganView()
                }
            }
            // 滚动列表时可交互式收起键盘；数字键盘另有工具栏「完成」按钮。
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("设置")
            .onAppear {
                draft = appState.settings
            }
            .alert("已保存", isPresented: $showSaved) {
                Button("好", role: .cancel) {}
            }
            .fileImporter(
                isPresented: $showSaveDirPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else {
                        appState.reportFileImportFailure("未返回目录")
                        return
                    }
                    guard url.startAccessingSecurityScopedResource() else {
                        appState.reportFileImportFailure("无法访问所选目录")
                        return
                    }
                    defer { url.stopAccessingSecurityScopedResource() }
                    do {
                        // 注意：macOS 专有的安全作用域 bookmark 选项在 iOS 上不可用，
                        // iOS 的 bookmark 天然携带 scoping，options 必须留空，否则 Codemagic 编译失败。
                        let data = try url.bookmarkData(
                            options: [],
                            includingResourceValuesForKeys: nil,
                            relativeTo: nil
                        )
                        draft.saveDirBookmark = data
                        draft.saveDirDisplayName = url.lastPathComponent
                        // 立即生效，避免用户还需再点「保存设置」。
                        appState.updateSettings(draft)
                    } catch {
                        appState.reportFileImportFailure(error.localizedDescription)
                    }
                case .failure(let error):
                    appState.reportFileImportFailure(error.localizedDescription)
                }
            }
        }
    }

    /// 收起当前第一响应者（键盘）。数字键盘无 return 键时必须由工具栏按钮触发。
    private func hideKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }
}
