import Foundation
import LegadoCore
import LegadoStorage
import LegadoPlayback

/// AppEnvironment 的听书 / 朗读扩展（Phase 5）：HTTP 引擎管理、导入导出、引擎创建与音频缓存统计。
extension AppEnvironment {

    // MARK: - HTTP TTS engines persistence

    func refreshHttpTTSEngines() async {
        guard let store else { return }
        httpTTSEngines = (try? await store.httpTTSEngines()) ?? []
    }

    @discardableResult
    func saveHttpTTS(_ engine: HttpTTS) async throws -> HttpTTS {
        let store = try requireStore()
        var target = engine
        if target.id <= 0 {
            target.id = (httpTTSEngines.map(\.id).max() ?? 0) + 1
        }
        try await store.saveHttpTTS(target)
        await refreshHttpTTSEngines()
        return target
    }

    func deleteHttpTTS(id: Int64) async throws {
        let store = try requireStore()
        try await store.deleteHttpTTS(id: id)
        await refreshHttpTTSEngines()
        if settings.ttsEngine == String(id) {
            updateSettings { $0.ttsEngine = "" }
        }
    }

    func httpTTSEngine(id: Int64) -> HttpTTS? {
        httpTTSEngines.first { $0.id == id }
    }

    // MARK: - Selection

    /// 当前全局朗读引擎选择（`settings.ttsEngine`：空或找不到对应 HTTP 引擎时回退系统 TTS）。
    func selectedSpeechEngine() -> ReadAloudEngineSelection {
        if let id = Int64(settings.ttsEngine), let engine = httpTTSEngine(id: id) {
            return .http(engine)
        }
        return .system
    }

    func selectSpeechEngine(_ selection: ReadAloudEngineSelection) {
        updateSettings { $0.ttsEngine = selection.engineID.map(String.init) ?? "" }
    }

    /// 按选择创建引擎实例（系统 TTS 或 HTTP TTS；HTTP 读取流式/缓存/登录设置）。
    func makeSpeechEngine(for selection: ReadAloudEngineSelection) -> any TTSEngine {
        switch selection {
        case .system:
            return SystemTTSEngine()
        case .http(let engine):
            return HTTPTTSEngine(
                engine: engine,
                http: httpClient,
                cache: audioCache,
                useStream: settings.ttsUseStream,
                cacheEnabled: settings.ttsCacheEnabled,
                loginState: HttpTTSRequestBuilder.defaultLoginState(for: engine)
            )
        }
    }

    // MARK: - Import / Export

    /// 解析导入的朗读引擎 JSON（数组或单个对象）；同 id 覆盖、缺失 id 自动分配。
    @discardableResult
    func importHttpTTSEngines(data: Data) async throws -> (imported: Int, updated: Int) {
        let store = try requireStore()
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw LegadoError.rule("不是有效的朗读引擎 JSON：\(error.localizedDescription)")
        }
        var itemData: [Data] = []
        if let array = object as? [Any] {
            for item in array {
                guard JSONSerialization.isValidJSONObject(item) else {
                    throw LegadoError.rule("朗读引擎条目不是 JSON 对象")
                }
                itemData.append(try JSONSerialization.data(withJSONObject: item))
            }
        } else if object is [String: Any] {
            itemData = [data]
        } else {
            throw LegadoError.rule("朗读引擎 JSON 顶层必须是数组或对象")
        }
        guard !itemData.isEmpty else { throw LegadoError.rule("没有可导入的朗读引擎") }
        let decoder = JSONDecoder()
        var engines: [HttpTTS] = []
        for data in itemData {
            do {
                engines.append(try decoder.decode(HttpTTS.self, from: data))
            } catch {
                throw LegadoError.rule("朗读引擎条目解析失败：\(error.localizedDescription)")
            }
        }
        let existing = Set(httpTTSEngines.map(\.id))
        var nextID = (httpTTSEngines.map(\.id).max() ?? 0) + 1
        var imported = 0
        var updated = 0
        for var engine in engines {
            if engine.id <= 0 {
                engine.id = nextID
                nextID += 1
            }
            if existing.contains(engine.id) || (httpTTSEngines.contains { $0.id == engine.id }) {
                updated += 1
            } else {
                imported += 1
            }
            try await store.saveHttpTTS(engine)
        }
        await refreshHttpTTSEngines()
        return (imported, updated)
    }

    /// 导出全部 HTTP 朗读引擎为 JSON 数据（prettyPrinted + sortedKeys）。
    func exportHttpTTSEnginesData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(httpTTSEngines)
    }

    // MARK: - Audio cache

    func audioCacheStats() async -> (count: Int, bytes: Int64) {
        let count = await audioCache.cachedFileCount()
        let bytes = await audioCache.totalBytes()
        return (count, bytes)
    }

    func clearAudioCache() async {
        await audioCache.clear()
    }

    // MARK: - System bridge

    func installReadAloudBridge() {
        guard readAloudBridge == nil else { return }
        let bridge = ReadAloudSystemBridge(controller: readAloud)
        readAloudBridge = bridge
        bridge.activate()
    }
}
