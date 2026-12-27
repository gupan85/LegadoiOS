import SwiftUI
import LegadoCore
import LegadoUI

/// 规则编辑辅助键盘持久化（UserDefaults，上限 50 条；默认内置常用规则片段）。
@MainActor
enum KeyboardAssistStore {
    static let storageKey = "legado.keyboardAssists.v1"
    static let limit = 50

    static func load() -> [KeyboardAssist] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let list = try? JSONDecoder().decode([KeyboardAssist].self, from: data) else {
            return KeyboardAssist.defaults
        }
        return Array(sorted(list).prefix(limit))
    }

    static func save(_ assists: [KeyboardAssist]) {
        let bounded = Array(sorted(assists).prefix(limit))
        if let data = try? JSONEncoder().encode(bounded) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    static func sorted(_ assists: [KeyboardAssist]) -> [KeyboardAssist] {
        assists.sorted { lhs, rhs in
            if lhs.serialNo != rhs.serialNo { return lhs.serialNo < rhs.serialNo }
            return lhs.id < rhs.id
        }
    }

    static func nextID(_ assists: [KeyboardAssist]) -> Int64 {
        (assists.map(\.id).max() ?? 0) + 1
    }

    /// 辅助键插入规则：文本以 `key` 结尾且 `value` 不同则替换结尾片段，否则追加 `value`。
    static func insert(_ assist: KeyboardAssist, into text: String) -> String {
        guard !assist.value.isEmpty else { return text }
        if !assist.key.isEmpty, assist.key != assist.value, text.hasSuffix(assist.key) {
            return String(text.dropLast(assist.key.count)) + assist.value
        }
        return text + assist.value
    }

    /// 校验新增项：key 不能为空、value 不能为空、key/value 长度上限 200 字符。
    static func validationError(key: String, value: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty { return "触发词不能为空" }
        if v.isEmpty { return "插入片段不能为空" }
        if k.count > 200 || v.count > 200 { return "触发词与插入片段不能超过 200 字符" }
        return nil
    }
}

/// 规则编辑辅助按键条：横向排列的片段按钮，点击把片段插入到绑定文本。
struct KeyboardAssistBar: View {
    let assists: [KeyboardAssist]
    let onInsert: (KeyboardAssist) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(assists) { assist in
                    Button {
                        onInsert(assist)
                    } label: {
                        Text(assist.key)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(.thinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("插入 \(assist.key)")
                    .accessibilityIdentifier("keyboardAssist.chip.\(assist.id)")
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 34)
        .accessibilityIdentifier("keyboardAssist.bar")
    }
}

/// 辅助键盘管理页（Phase 9）：开关、按键列表（增删）、恢复默认。
struct KeyboardAssistView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(\.legadoTheme) private var theme

    @State private var assists: [KeyboardAssist] = []
    @State private var newKey = ""
    @State private var newValue = ""
    @State private var errorMessage: String?
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Toggle("在书源/JS 编辑页显示辅助按键条", isOn: Binding(
                    get: { app.settings.keyboardAssistEnabled },
                    set: { app.setKeyboardAssistEnabled($0) }
                ))
                .accessibilityIdentifier("keyboardAssist.enabled")
            } footer: {
                Text("开启后，在书源编辑页的主脚本（mainJs）与规则输入区下方显示辅助按键条；点击片段追加到文本，若文本以触发词结尾则替换该触发词。")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("触发词（如 @css:）", text: $newKey)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("keyboardAssist.newKey")
                    Divider().frame(height: 22)
                    TextField("插入片段", text: $newValue)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("keyboardAssist.newValue")
                }
                Button {
                    add()
                } label: {
                    Label("添加辅助按键", systemImage: "plus.circle")
                }
                .disabled(assists.count >= KeyboardAssistStore.limit)
                .accessibilityIdentifier("keyboardAssist.add")
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("keyboardAssist.error")
                }
            } header: {
                Text("新增（\(assists.count)/\(KeyboardAssistStore.limit)）")
            }

            Section {
                if assists.isEmpty {
                    Text("还没有辅助按键")
                        .font(.footnote)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityIdentifier("keyboardAssist.empty")
                } else {
                    ForEach(assists) { assist in
                        HStack(alignment: .top, spacing: 10) {
                            Text(assist.key)
                                .font(.footnote.monospaced().weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .frame(minWidth: 64, alignment: .leading)
                            Text(assist.value)
                                .font(.caption.monospaced())
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("keyboardAssist.row.\(assist.id)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                delete(assist)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            .legadoDestructiveAction()
                            .accessibilityIdentifier("keyboardAssist.delete.\(assist.id)")
                        }
                    }
                }
                Button(role: .destructive) {
                    reset()
                } label: {
                    Label("恢复默认辅助按键", systemImage: "arrow.counterclockwise")
                }
                .legadoInlineDestructiveAction()
                .accessibilityIdentifier("keyboardAssist.reset")
            } header: {
                Text("按键列表")
            } footer: {
                Text("最多保存 \(KeyboardAssistStore.limit) 条；长按或左滑可删除。默认内置 @css:、<js>、{{}}、##、@XPath:、@Json:、@js:、java.、source.、getString(。")
            }
        }
        .legadoListStyle(theme)
        .navigationTitle("辅助键盘")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !loaded else { return }
            loaded = true
            assists = KeyboardAssistStore.load()
        }
    }

    private func add() {
        if let error = KeyboardAssistStore.validationError(key: newKey, value: newValue) {
            errorMessage = error
            return
        }
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !assists.contains(where: { $0.key == key && $0.value == value }) else {
            errorMessage = "已存在相同的辅助按键"
            return
        }
        let assist = KeyboardAssist(
            id: KeyboardAssistStore.nextID(assists), type: 0, key: key, value: value,
            serialNo: (assists.map(\.serialNo).max() ?? -1) + 1
        )
        assists = KeyboardAssistStore.sorted(assists + [assist])
        KeyboardAssistStore.save(assists)
        newKey = ""
        newValue = ""
        errorMessage = nil
    }

    private func delete(_ assist: KeyboardAssist) {
        assists.removeAll { $0.id == assist.id }
        KeyboardAssistStore.save(assists)
    }

    private func reset() {
        KeyboardAssistStore.reset()
        assists = KeyboardAssistStore.load()
        errorMessage = nil
    }
}
