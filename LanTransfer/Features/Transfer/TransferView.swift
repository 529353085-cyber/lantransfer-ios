//
//  TransferView.swift
//  章鱼快传
//
//  进行中任务列表；历史传输记录已独立到「记录」标签页（RecordsView）。
//

import SwiftUI
import Foundation
import UIKit

struct TransferView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                activeTaskList

                PromoSloganView()
                    .padding(.bottom, 6)
            }
            .navigationTitle("传输")
        // 「无法打开所在文件夹」alert 已移到 ContentView 全局 overlay，
        // 保证从「记录」页点按时也有可见反馈（原 alert 只挂在传输页，记录页看不到）。
        }
    }

    // MARK: - 进行中

    private var activeTaskList: some View {
        Group {
            if appState.activeTasks.isEmpty {
                EmptyStateView(
                    systemImage: "arrow.left.arrow.right",
                    title: "暂无进行中的传输",
                    message: "从设备页选择文件或文件夹开始传输"
                )
            } else {
                List(appState.activeTasks) { task in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: task.direction == .send ? "arrow.up.circle" : "arrow.down.circle")
                                .foregroundStyle(Color.accentColor)
                            Text(currentName(of: task))
                                .lineLimit(1)
                            Spacer()
                            Text(transferStatusText(task.status))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: task.progress)
                        HStack {
                            Text("已传 \(transferFormatSize(task.transferredBytes)) / \(transferFormatSize(task.totalSize))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(transferFormatSpeed(task.speedBps))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appState.cancelTask(task.id)
                        } label: {
                            Text("取消")
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func currentName(of task: TransferTask) -> String {
        if !task.currentFileName.isEmpty { return task.currentFileName }
        return task.files.first?.displayName ?? "传输任务"
    }
}

// MARK: - 传输记录行（独立「记录」页复用）

/// 记录行组件放在本文件，供 RecordsView 复用，保持「所在文件夹」入口与失败兜底一致。
struct TransferRecordRow: View {
    @EnvironmentObject var appState: AppState

    let record: TransferRecord
    let isSelected: Bool
    let showsSelection: Bool
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                onToggle()
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "取消选择" : "选择记录")

            VStack(alignment: .leading, spacing: 4) {
                Text(record.fileName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(record.direction == .send ? "发送" : "接收")
                    Text("·")
                    Text(transferStatusText(record.status))
                    Text("·")
                    Text(transferFormatSize(record.fileSize))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text("\(record.peerName) · \(transferFormatSpeed(record.avgSpeedBps)) · \(transferTimestampText(record.timestamp))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // 手势只覆盖信息区，不拦截右侧「所在文件夹 / 删除」按钮。
            .contentShape(Rectangle())
            .onTapGesture {
                if showsSelection { onToggle() }
            }
            .onLongPressGesture {
                onToggle()
            }

            Spacer(minLength: 4)

            VStack(spacing: 6) {
                Button(record.mime == "application/x-lantransfer-folder" ? "打开文件夹" : "所在文件夹") {
                    appState.openContainingFolder(record.localPath, mime: record.mime)
                }
                .buttonStyle(.bordered)
                .font(.caption)

                Button("删除") {
                    onDelete()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }
}

// MARK: - 格式化（模块内共享，避免跨文件重复实现）

func transferFormatSpeed(_ bytesPerSec: Int64) -> String {
    if bytesPerSec < 1024 {
        return "\(bytesPerSec) B/s"
    } else if bytesPerSec < 1024 * 1024 {
        return String(format: "%.1f KB/s", Double(bytesPerSec) / 1024.0)
    } else {
        return String(format: "%.2f MB/s", Double(bytesPerSec) / (1024.0 * 1024.0))
    }
}

func transferFormatSize(_ bytes: Int64) -> String {
    if bytes < 1024 {
        return "\(bytes) B"
    } else if bytes < 1024 * 1024 {
        return String(format: "%.1f KB", Double(bytes) / 1024.0)
    } else if bytes < 1024 * 1024 * 1024 {
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    } else {
        return String(format: "%.2f GB", Double(bytes) / (1024.0 * 1024.0 * 1024.0))
    }
}

func transferTimestampText(_ milliseconds: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter.string(from: date)
}
