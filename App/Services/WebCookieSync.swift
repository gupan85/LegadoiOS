import Foundation
import WebKit

/// WebView 登录与原生请求的 Cookie 双向同步（Phase 7）：
/// `WKWebView`（`WKHTTPCookieStore`）↔ `HTTPCookieStorage.shared`（`URLSessionHTTPClient` 共享同一存储）。
/// 纯 Cookie 合并逻辑可脱离 WKWebView 单测；`mergeIntoWebView` / `syncAfterLogin` 需在主线程使用。
enum WebCookieSync {
    static func identityKey(_ cookie: HTTPCookie) -> String {
        "\(cookie.name)|\(cookie.domain)|\(cookie.path)"
    }

    /// 把 WebView 中的 Cookie 合并进 `HTTPCookieStorage`；返回新增或值发生变化的条数。
    @discardableResult
    static func importFromWeb(_ cookies: [HTTPCookie], into storage: HTTPCookieStorage = .shared) -> Int {
        let existing = storage.cookies ?? []
        var changed = 0
        for cookie in cookies {
            let key = identityKey(cookie)
            if let old = existing.first(where: { identityKey($0) == key }),
               old.value == cookie.value, old.expiresDate == cookie.expiresDate {
                continue
            }
            storage.setCookie(cookie)
            changed += 1
        }
        return changed
    }

    /// 原生存储中适用于该地址的未过期 Cookie（用于在打开登录页前注入 WebView）。
    static func exportToWebCookies(for url: URL, from storage: HTTPCookieStorage = .shared) -> [HTTPCookie] {
        let now = Date()
        return (storage.cookies(for: url) ?? []).filter { cookie in
            guard let expires = cookie.expiresDate else { return true }
            return expires > now
        }
    }

    /// 该地址的 `Cookie` 请求头值（name=value; name2=value2）。
    static func cookieHeader(for url: URL, from storage: HTTPCookieStorage = .shared) -> String? {
        let cookies = exportToWebCookies(for: url, from: storage)
        guard !cookies.isEmpty else { return nil }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    // MARK: - WKWebView

    @MainActor
    private static func allCookies(of store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in continuation.resume(returning: cookies) }
        }
    }

    @MainActor
    private static func setCookie(_ cookie: HTTPCookie, in store: WKHTTPCookieStore) async {
        await withCheckedContinuation { continuation in
            store.setCookie(cookie) { continuation.resume() }
        }
    }

    /// 打开登录页前：把原生存储中该地址的 Cookie 注入 WebView 的 Cookie 存储。
    @MainActor
    @discardableResult
    static func mergeIntoWebView(_ webView: WKWebView, for url: URL, from storage: HTTPCookieStorage = .shared) async -> Int {
        let cookies = exportToWebCookies(for: url, from: storage)
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for cookie in cookies {
            await setCookie(cookie, in: store)
        }
        return cookies.count
    }

    /// 登录完成/点击完成时：读取 WebView 全部 Cookie 并合并进 `HTTPCookieStorage`。
    @MainActor
    @discardableResult
    static func syncAfterLogin(_ webView: WKWebView, storage: HTTPCookieStorage = .shared) async -> (changed: Int, cookies: [HTTPCookie]) {
        let cookies = await allCookies(of: webView.configuration.websiteDataStore.httpCookieStore)
        let changed = importFromWeb(cookies, into: storage)
        return (changed, cookies)
    }
}
