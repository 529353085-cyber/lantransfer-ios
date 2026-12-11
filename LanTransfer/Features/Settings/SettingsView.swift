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
    @State private var newFolderName = ""
    @State private var dirListVersion = 0
    @State private var folderNotice = ""

    private let chunkOptions = [1, 2, 4, 8, 16]

    /// App 沙盒 Documents 根目录，在「文件」App 中显示为「章鱼快传」。
    private var documentsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 当前实际生效的保存位置完整路径（AppState 已在点击时即时解析 bookmark）。
    /// 显示真路径而不是只显示显示名，避免用户误以为「设置没生效」。
    private var effectiveSavePath: String {
        appState.resolvedSaveRoot?.path ?? documentsRoot.path
    }

    /// App Documents 下的全部子目录名；dirListVersion 变化时重算，供新建后即时刷新。
    private var subdirectories: [String] {
        _ = dirListVersion
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: documentsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.compactMap { url -> String? in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return url.lastPathComponent
        }.sorted()
    }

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
                    Text("未设置时，接收文件保存在 App 的「章鱼快传」目录，这是默认位置，无需设置。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    // Bug4：说明「保存位置」的真实作用范围，消除「默认=已设置」「改它能找到/发送已有文件」的误解。
                    Text("注意：此设置只决定【以后接收】的文件存到哪里，不会移动已收到的文件，也不影响发送。要转发已收到的文件，请到「设备」页点「从已接收文件选择发送」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // 新用户目录列表为空时，不知道要先在下方新建子文件夹才能点选，
                    // 表现即“设置不了保存目录”；此处显式引导操作路径。
                    Text("若下方目录列表为空，请先在下方输入框新建子文件夹，再点选它即可设为保存位置。")
                        .font(.caption)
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
                                folderNotice = "已恢复默认：之后接收的文件会存到「章鱼快传」根目录"
                            }
                            .font(.caption)
                        }
                    } else {
                        Text("当前：默认（章鱼快传 根目录）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // 完整可读路径：让用户一眼确认设置是否真的生效（历史文件仍在根目录时不再误判）。
                    Text("实际保存路径：\(effectiveSavePath)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    // App 内自建目录列表，不依赖系统文件选择器。
                    Button {
                        draft.saveDirBookmark = nil
                        draft.saveDirDisplayName = ""
                        appState.updateSettings(draft)
                        folderNotice = "已恢复默认：之后接收的文件会存到「章鱼快传」根目录"
                    } label: {
                        HStack {
                            Image(systemName: "folder")
                            Text("默认（章鱼快传 根目录）")
                            Spacer()
                            if draft.saveDirBookmark == nil {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }

                    ForEach(subdirectories, id: \.self) { name in
                        Button {
                            selectDirectory(named: name)
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                Text(name)
                                Spacer()
                                if draft.saveDirDisplayName == name {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }

                    HStack {
                        TextField("新建子文件夹名称", text: $newFolderName)
                            .onSubmit { createSubfolder() }
                        Button("新建") { createSubfolder() }
                    }
                    if !folderNotice.isEmpty {
                        Text(folderNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("保存设置") {
                        appState.updateSettings(draft)
                        showSaved = true
                    }
                    .frame(maxWidth: .infinity)
                }

                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.13")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("构建")
                        Spacer()
                        Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "14")
                            .foregroundStyle(.secondary)
                    }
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
        }
    }

    /// 选中 App Documents 下的某个子目录作为保存位置，生成 bookmark 后立即生效。
    private func selectDirectory(named name: String) {
        let url = documentsRoot.appendingPathComponent(name, isDirectory: true)
        do {
            // 注意：macOS 专有的安全作用域选项在 iOS 上不可用，iOS bookmark 天然携带 scoping。
            let data = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            draft.saveDirBookmark = data
            draft.saveDirDisplayName = name
            appState.updateSettings(draft)
            // 即时可见反馈：点选后立刻告知设置成功与新落点，消除「设置没用」的错觉。
            folderNotice = "已设为保存位置：「\(name)」，之后接收的文件会存到这里"
        } catch {
            appState.reportFileImportFailure(error.localizedDescription)
        }
    }

    /// 在 App Documents 下新建子文件夹，成功后刷新列表并给出可见提示。
    private func createSubfolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            folderNotice = "请输入文件夹名称"
            return
        }
        guard !name.contains("/") else {
            folderNotice = "文件夹名称不能包含斜杠"
            return
        }
        let target = documentsRoot.appendingPathComponent(name, isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) {
            folderNotice = "同名文件夹已存在"
            return
        }
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            newFolderName = ""
            dirListVersion += 1
            folderNotice = "已创建文件夹「\(name)」"
        } catch {
            folderNotice = "创建失败：\(error.localizedDescription)"
            appState.reportFileImportFailure(error.localizedDescription)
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
