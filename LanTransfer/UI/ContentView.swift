//
//  ContentView.swift
//  章鱼快传
//
//  主容器：五个标签页，并全局覆盖接收请求弹窗与完成提示。
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        TabView {
            DeviceListView()
                .tabItem {
                    Label("设备", systemImage: "devices2")
                }

            TransferView()
                .tabItem {
                    Label("传输", systemImage: "arrow.left.arrow.right")
                }

            RecordsView()
                .tabItem {
                    Label("记录", systemImage: "clock.arrow.circlepath")
                }

            ChatConversationListView()
                .tabItem {
                    Label("聊天", systemImage: "bubble.left.and.bubble.right")
                }
                // 未读红点：0 时传 nil 隐藏，>0 显示具体条数。
                // 三元两侧都显式标注 Int?，避免 Swift 把 nil 推断到 Int 上下文导致编译失败。
                .badge(appState.totalUnreadCount > 0 ? (appState.totalUnreadCount as Int?) : (nil as Int?))

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
        }
        .overlay {
            if let request = appState.incoming {
                IncomingRequestView(request: request)
            }
        }
        .alert(item: $appState.notice) { notice in
            Alert(
                title: Text(notice.title),
                message: Text(notice.message),
                dismissButton: .default(Text("知道了"))
            )
        }
        // 全局「无法打开所在文件夹」提示：从设备页/传输页/记录页点按都可见。
        // 原实现挂在 TransferView 上，从记录页点按失败时用户看不到任何反馈。
        .alert("无法打开系统「文件」App", isPresented: Binding(
            get: { appState.folderOpenFailedPath != nil },
            set: { if !$0 { appState.folderOpenFailedPath = nil } }
        )) {
            Button("重试打开目录") {
                if let path = appState.folderOpenFailedPath { appState.openContainingFolder(path) }
                appState.folderOpenFailedPath = nil
            }
            Button("复制路径") {
                UIPasteboard.general.string = appState.folderLocationHint ?? ""
                appState.folderOpenFailedPath = nil
            }
            Button("改为预览文件") {
                if let path = appState.folderOpenFailedPath { appState.openFile(path) }
                appState.folderOpenFailedPath = nil
            }
            Button("取消", role: .cancel) {
                appState.folderOpenFailedPath = nil
            }
        } message: {
            Text(appState.folderLocationHint
                ?? "请到「文件」→「我的 iPhone」→「章鱼快传」查看接收目录，或改为预览该文件。")
        }
        // 受支持的目录定位：UIDocumentPickerViewController 替代私有 shareddocuments:// scheme。
        .sheet(isPresented: Binding(
            get: { appState.folderPickerRequest != nil },
            set: { if !$0 { appState.folderPickerRequest = nil } }
        )) {
            if let directoryURL = appState.folderPickerRequest {
                FolderPickerView(directoryURL: directoryURL) {
                    appState.folderPickerRequest = nil
                }
            }
        }
        .onAppear {
            appState.refreshDevices()
        }
    }
}

// MARK: - 目录定位（受支持 API）

/// 用 UIDocumentPickerViewController 让用户在「文件」App 中定位接收目录。
/// shareddocuments:// 是私有 scheme：iOS 14.6+/15+ 只拉起文件 App 不跳转，
/// 且 UIApplication.open 的 success=true 会让原回退分支永不执行。
private struct FolderPickerView: UIViewControllerRepresentable {
    let directoryURL: URL
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        // directoryURL 只接受 security-scoped URL（bookmark 解析结果）；
        // AppState 传入的裸沙盒路径会被系统静默忽略（Apple 论坛 718369）。
        picker.directoryURL = directoryURL
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDismiss: () -> Void
        init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}
