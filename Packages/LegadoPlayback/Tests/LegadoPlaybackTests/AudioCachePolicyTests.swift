import Testing
import Foundation
@testable import LegadoPlayback
import LegadoCore
import LegadoNetwork

@Suite("Phase 6 音频缓存策略与 LRU 淘汰")
struct AudioCachePolicyTests {

    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("legado-audiocache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func wavData(size: Int) -> Data {
        var data = Data("RIFF".utf8)
        data.append(Data(repeating: 0x41, count: max(0, size - 4)))
        return data
    }

    private func makeService(
        dir: URL, payloadSize: Int = 256, policy: AudioCachePolicy = .default
    ) -> AudioCacheService {
        let data = wavData(size: payloadSize)
        return AudioCacheService(directory: dir, loader: { request in
            HTTPResponse(url: request.url, statusCode: 200, headers: ["Content-Type": "audio/wav"], data: data)
        }, policy: policy)
    }

    private func fetch(_ service: AudioCacheService, text: String) async throws {
        let request = HTTPRequest(url: URL(string: "https://tts.example/\(text)")!)
        _ = try await service.loadOrFetch(engineID: 1, text: text, request: request, contentType: "audio/wav", useCache: true)
    }

    @Test("默认策略 200MB / 500 个文件；策略值可配置并夹紧非负")
    func defaultPolicy() {
        let policy = AudioCachePolicy.default
        #expect(policy.maxTotalBytes == 200 * 1024 * 1024)
        #expect(policy.maxFiles == 500)
        let clamped = AudioCachePolicy(maxTotalBytes: -1, maxFiles: -5)
        #expect(clamped.maxTotalBytes == 0)
        #expect(clamped.maxFiles == 0)
        let custom = AudioCachePolicy(maxTotalBytes: 1024, maxFiles: 2)
        #expect(custom.maxTotalBytes == 1024)
        #expect(custom.maxFiles == 2)
    }

    @Test("写入超文件数上限：总量/文件数不超限，保留最新写入的文件")
    func maxFilesEviction() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = makeService(dir: dir, payloadSize: 256, policy: AudioCachePolicy(maxTotalBytes: 10_000_000, maxFiles: 3))

        for index in 0..<5 {
            try await fetch(service, text: "sentence-\(index)")
            try await Task.sleep(for: .milliseconds(15))
        }
        let stats = await service.stats()
        #expect(stats.fileCount == 3)
        #expect(stats.totalBytes <= 3 * 256)
        #expect(!stats.isOverLimit)
        #expect(stats.policy.maxFiles == 3)
        // 最早的两条被淘汰，最新三条保留
        #expect(await service.cachedData(engineID: 1, text: "sentence-0", contentType: "audio/wav") == nil)
        #expect(await service.cachedData(engineID: 1, text: "sentence-1", contentType: "audio/wav") == nil)
        for index in 2..<5 {
            #expect(await service.cachedData(engineID: 1, text: "sentence-\(index)", contentType: "audio/wav") != nil)
        }
    }

    @Test("写入超字节上限：按最久未使用淘汰直到总量不超限")
    func maxBytesEviction() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = makeService(dir: dir, payloadSize: 1000, policy: AudioCachePolicy(maxTotalBytes: 2500, maxFiles: 100))
        for index in 0..<5 {
            try await fetch(service, text: "bytes-\(index)")
            try await Task.sleep(for: .milliseconds(15))
        }
        let stats = await service.stats()
        #expect(stats.totalBytes <= 2500)
        #expect(stats.fileCount == 2)
        #expect(!stats.isOverLimit)
        #expect(await service.cachedData(engineID: 1, text: "bytes-0", contentType: "audio/wav") == nil)
        #expect(await service.cachedData(engineID: 1, text: "bytes-3", contentType: "audio/wav") != nil)
        #expect(await service.cachedData(engineID: 1, text: "bytes-4", contentType: "audio/wav") != nil)
    }

    @Test("LRU：最近访问（命中）的文件保留，未被访问的最旧文件先淘汰")
    func lruKeepsRecentlyUsed() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = makeService(dir: dir, payloadSize: 512, policy: AudioCachePolicy(maxTotalBytes: 10_000_000, maxFiles: 2))
        try await fetch(service, text: "A")
        try await Task.sleep(for: .milliseconds(25))
        try await fetch(service, text: "B")
        try await Task.sleep(for: .milliseconds(25))
        // 命中 A → 刷新 A 的修改时间，A 变为最近使用；B 成为最旧
        #expect(await service.cachedData(engineID: 1, text: "A", contentType: "audio/wav") != nil)
        try await Task.sleep(for: .milliseconds(25))
        try await fetch(service, text: "C")
        #expect(await service.stats().fileCount == 2)
        #expect(await service.cachedData(engineID: 1, text: "A", contentType: "audio/wav") != nil)
        #expect(await service.cachedData(engineID: 1, text: "B", contentType: "audio/wav") == nil)
        #expect(await service.cachedData(engineID: 1, text: "C", contentType: "audio/wav") != nil)
    }

    @Test("策略下调后手动 enforceLimit 生效；clear 清空全部缓存")
    func updatePolicyEnforceAndClear() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = makeService(dir: dir, payloadSize: 400, policy: AudioCachePolicy(maxTotalBytes: 100_000, maxFiles: 50))
        for index in 0..<4 {
            try await fetch(service, text: "p-\(index)")
            try await Task.sleep(for: .milliseconds(12))
        }
        #expect(await service.stats().fileCount == 4)

        await service.updatePolicy(AudioCachePolicy(maxTotalBytes: 900, maxFiles: 2))
        let removed = await service.enforceLimit()
        #expect(removed == 2)
        let stats = await service.stats()
        #expect(stats.fileCount == 2)
        #expect(stats.totalBytes <= 900)
        #expect(!stats.isOverLimit)
        #expect(await service.enforceLimit() == 0)

        await service.clear()
        let cleared = await service.stats()
        #expect(cleared.fileCount == 0)
        #expect(cleared.totalBytes == 0)
        #expect(await service.cachedFileCount() == 0)
        #expect(await service.totalBytes() == 0)
    }

    @Test("并发写入安全：多个请求同时写入后仍满足上限")
    func concurrentWritesStayBounded() async throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = makeService(dir: dir, payloadSize: 300, policy: AudioCachePolicy(maxTotalBytes: 3000, maxFiles: 8))
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let request = HTTPRequest(url: URL(string: "https://tts.example/c-\(index)")!)
                    _ = try? await service.loadOrFetch(engineID: 1, text: "concurrent-\(index)", request: request, contentType: "audio/wav", useCache: true)
                }
            }
        }
        let stats = await service.stats()
        #expect(stats.fileCount <= 8)
        #expect(stats.totalBytes <= 3000)
        #expect(!stats.isOverLimit)
        // 再次 enforce 不应继续删除
        #expect(await service.enforceLimit() == 0)
    }
}
