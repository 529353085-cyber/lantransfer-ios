//
//  DocumentPickerHost.swift
//  章鱼快传
//
//  用 UIKit UIDocumentPickerViewController 替代 SwiftUI 文件导入组件：
//  后者在真 iPhone 上存在选择完成后 completion 不回调、sheet 不关闭的已知问题
//  （模拟器 / iPad 正常）。改用 UIKit delegate 回调后真机行为正常。
//
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 共享的文件/文件夹选择器宿主。
/// - `.files`：允许多选，内容类型 `.item`（所有文件系统对象根类型）。
/// - `.folder`：只允许单选，内容类型 `.folder`。
struct DocumentPickerHost: UIViewControllerRepresentable {
    enum Kind {
        case files
        case folder
    }

    let kind: Kind
    let onPick: ([URL]) -> Void
    /// 用户取消时回调，供外层把 presentation binding 置回 false。
    var onCancel: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = (kind == .files) ? [.item] : [.folder]
        // asCopy:false 返回 security-scoped URL，TransferManager 会 startAccessing；
        // asCopy:true 会把大文件先复制进沙盒，故不用。
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        vc.allowsMultipleSelection = (kind == .files)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: (() -> Void)?

        init(onPick: @escaping ([URL]) -> Void, onCancel: (() -> Void)? = nil) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            print("[章鱼快传] didPick urls=\(urls.count)")
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel?()
        }
    }
}
