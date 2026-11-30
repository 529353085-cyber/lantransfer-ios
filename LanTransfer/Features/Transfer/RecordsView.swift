//
//  RecordsView.swift
//  章鱼快传
//
//  独立传输记录页：关键字检索、方向/结果/日期筛选、多选批量删除与打开所在文件夹。
//  功能对齐 Android RecordsScreen，但筛选在 SwiftUI 视图内完成（iOS 存储层直接提供全部记录）。
//

import SwiftUI
import Foundation

struct RecordsView: View {
    @EnvironmentObject var appState: AppState

    // MARK: - 筛选状态

    @State private var keyword: String = ""
    @State private var directionFilter: Direction? = nil
    @State private var statusFilter: TaskStatus? = nil
    @State private var fromText: String = ""
    @State private var toText: String = ""
    @State private var fromDate: Date? = nil
    @State private var toDate: Date? = nil
    @State private var normalOnly: Bool = false

    // MARK: - 多选状态

    @State private var selectedIds: Set<String> = []
    @State private var confirmDelete: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                searchField
                filterChips
                dateRangeRow
                normalOnlyRow

                Group {
                    if filteredRecords.isEmpty {
                        EmptyStateView(
                            systemImage: "clock.arrow.circlepath",
                            title: "暂无传输记录",
                            message: "完成一次传输后，记录会显示在这里；也可调整筛选条件"
                        )
                        Spacer()
                    } else {
                        List {
                            ForEach(filteredRecords) { record in
                                TransferRecordRow(
                                    record: record,
                                    isSelected: selectedIds.contains(record.id),
                                    showsSelection: !selectedIds.isEmpty,
                                    onToggle: { toggleSelection(record.id) },
                                    onDelete: { deleteOne(record) }
                                )
                                .padding(.vertical, 2)
                            }
                        }
                        .listStyle(.plain)
                    }
                }

                PromoSloganView()
                    .padding(.bottom, 6)
            }
            .navigationTitle("传输记录")
            .toolbar {
                if !selectedIds.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        HStack(spacing: 12) {
                            Button("取消多选") {
                                selectedIds.removeAll()
                            }
                            Button("批量删除(\(selectedIds.count))") {
                                confirmDelete = true
                            }
                        }
                    }
                }
            }
            .alert("批量删除记录", isPresented: $confirmDelete) {
                Button("删除", role: .destructive) {
                    appState.deleteRecords(selectedIds)
                    selectedIds.removeAll()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("确定删除选中的 \(selectedIds.count) 条传输记录吗？此操作不可撤销。")
            }
        }
        .onAppear { appState.reloadRecords() }
    }

    // MARK: - 筛选结果

    /// 所有条件按 AND 叠加，与 Android RecordsViewModel 的 queryRecords 语义一致。
    private var filteredRecords: [TransferRecord] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromMillis = fromDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        // 截止日解析后 +1 天，等价于 Android 的 to + 86_400_000 毫秒（含当日）。
        let toMillis = toDate.map { Int64($0.timeIntervalSince1970 * 1000) }

        return appState.records.filter { record in
            if !trimmedKeyword.isEmpty {
                let matched = record.fileName.localizedCaseInsensitiveContains(trimmedKeyword)
                    || record.peerName.localizedCaseInsensitiveContains(trimmedKeyword)
                    || record.peerIp.localizedCaseInsensitiveContains(trimmedKeyword)
                guard matched else { return false }
            }
            if let selected = directionFilter, !(record.direction == selected) { return false }
            if let selected = statusFilter, !(record.status == selected) { return false }
            if let fromMillis = fromMillis, record.timestamp < fromMillis { return false }
            if let toMillis = toMillis, record.timestamp >= toMillis { return false }
            // category 为 nil 或 .normal 都视为普通文件；仅排除 .chatImage。
            if normalOnly, let category = record.category, category == .chatImage { return false }
            return true
        }
    }

    // MARK: - 顶部控件

    private var searchField: some View {
        TextField("搜索文件名 / 对端 / IP", text: $keyword)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .padding(.horizontal)
    }

    private var filterChips: some View {
        HStack(spacing: 8) {
            filterChip(title: "发送", selected: isDirectionSelected(.send)) {
                toggleDirection(.send)
            }
            filterChip(title: "接收", selected: isDirectionSelected(.receive)) {
                toggleDirection(.receive)
            }
            filterChip(title: "成功", selected: isStatusSelected(.success)) {
                toggleStatus(.success)
            }
            filterChip(title: "失败", selected: isStatusSelected(.failed)) {
                toggleStatus(.failed)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
    }

    /// SwiftUI 无原生 FilterChip，用 Button + 背景色模拟选中态。
    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    (selected ? Color.accentColor : Color.secondary)
                        .opacity(selected ? 0.22 : 0.12)
                )
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .cornerRadius(14)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var dateRangeRow: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                TextField("起始 yyyy-MM-dd", text: $fromText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                TextField("截止 yyyy-MM-dd", text: $toText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }
            HStack(spacing: 12) {
                Button("搜索") { applyDateFilter() }
                    .buttonStyle(.borderedProminent)
                Button("重置") { resetFilters() }
                    .buttonStyle(.borderless)
                Spacer()
            }
        }
        .padding(.horizontal)
    }

    private var normalOnlyRow: some View {
        Toggle(isOn: $normalOnly) {
            Text("仅显示普通文件（聊天图片记录仍保留）")
                .font(.subheadline)
        }
        .toggleStyle(.switch)
        .padding(.horizontal)
    }

    // MARK: - 交互

    private func isDirectionSelected(_ value: Direction) -> Bool {
        guard let selected = directionFilter else { return false }
        return selected == value
    }

    private func isStatusSelected(_ value: TaskStatus) -> Bool {
        guard let selected = statusFilter else { return false }
        return selected == value
    }

    /// 方向/状态各自二选一，再次点击同一项即取消筛选。
    private func toggleDirection(_ value: Direction) {
        if let current = directionFilter, current == value {
            directionFilter = nil
        } else {
            directionFilter = value
        }
    }

    private func toggleStatus(_ value: TaskStatus) {
        if let current = statusFilter, current == value {
            statusFilter = nil
        } else {
            statusFilter = value
        }
    }

    /// 每次日期搜索都新建 DateFormatter，避免共享实例的线程安全问题。
    private func parseDay(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func applyDateFilter() {
        fromDate = parseDay(fromText)
        toDate = parseDay(toText).map { $0.addingTimeInterval(86_400) }
    }

    /// 与 Android 重置按钮一致：清空关键字/方向/结果/日期，保留 normalOnly 开关。
    private func resetFilters() {
        keyword = ""
        directionFilter = nil
        statusFilter = nil
        fromText = ""
        toText = ""
        fromDate = nil
        toDate = nil
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func deleteOne(_ record: TransferRecord) {
        appState.deleteRecords([record.id])
        selectedIds.remove(record.id)
    }
}
