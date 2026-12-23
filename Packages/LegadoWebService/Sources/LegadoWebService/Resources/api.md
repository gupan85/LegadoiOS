# 阅读（LegadoiOS）本地 Web 服务与 MCP 接口

> 仅在前台可用：iOS 不允许应用在后台长期监听端口，App 进入后台或服务关闭后，所有地址立即失效。
> 请在可信局域网内使用；服务默认监听全部本地网络接口，`Host`/`Origin` 仅允许本机与设备当前局域网地址。

## 1. 访问令牌与安全策略

- 令牌在 App「我的 → Web 与 MCP 服务」中配置，保存在本机 Keychain，不进入备份；未配置令牌时，受保护接口无需鉴权即可访问，建议始终配置。
- 请求可任选一种方式携带令牌：
  - 请求头 `X-Legado-Token: <令牌>`（推荐）；
  - 请求头 `Authorization: Bearer <令牌>`；
  - 查询参数 `?token=<令牌>`（仅建议调试用）。
- `Host` 必须为 `localhost` / `127.0.0.1` / `::1` 或本机当前局域网 IPv4；带 `Origin` 的请求其主机也必须在白名单内，否则返回 `403`。
- 受保护范围：除 `/`、`/index.html`、`/assets/*`、`/api.md`、`/favicon.ico` 外的全部 HTTP 接口、`/mcp` 以及 WebSocket 消息。令牌缺失或错误返回 `401`。
- 所有响应带 `X-Content-Type-Options: nosniff`、`Cache-Control: no-store`。

## 2. 默认端口

| 服务 | 默认端口 | 说明 |
|---|---|---|
| Web HTTP | `1122` | 内置 Web 书架、WiFi 传书、接口文档 `/api.md` |
| WebSocket | `1123`（Web 端口 + 1） | 文本消息：搜索 / 书源调试 / RSS 调试 |
| MCP | `1236` | Streamable HTTP，端点 `/mcp` |

端口可在设置页修改（建议 1024–65530）。

## 3. 返回信封

除静态资源、`/api.md`、`/mcp` 外，HTTP 接口统一返回：

```json
{ "isSuccess": true, "errorMsg": "", "data": null }
```

失败时 `isSuccess=false`、`errorMsg` 为中文错误说明；参数错误通常仍返回 HTTP 200，安全校验失败返回 `401`/`403`，接口不存在返回 `404`。

## 4. 内置 Web 书架与 WiFi 传书

浏览器打开 `http://<设备IP>:1122/`：

1. 在顶部输入访问令牌并点击「连接」（令牌只保存在当前标签页会话 `sessionStorage`）；
2. **书架**：浏览书架、目录、正文；
3. **WiFi 传书**：拖拽或多选上传 TXT / EPUB 等文件，上传后写入 App 导入目录并尝试自动导入书架；
4. **书源 / 书源校验 / 替换规则 / HTTP 日志 / 订阅 / 帮助**：与下列接口一一对应。

`/api.md` 即本文档（`text/markdown`）。

## 5. Web 接口

### 5.1 书籍（BookController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getBookshelf` | – | 书架全部书籍（`Book` 数组） |
| GET | `/getChapterList` | `url` | 章节目录；本地无目录时返回错误，在线书为空时自动刷新目录 |
| GET | `/refreshToc` | `url` | 重新拉取目录并写库（在线书走规则引擎；本地书读取已保存章节） |
| GET | `/getBookContent` | `url`, `index` | 第 `index` 章正文文本；在线书结果缓存于 `caches` 表 |
| POST | `/saveBook` | body: `Book` JSON | 新增或覆盖书籍 |
| POST | `/deleteBook` | body: `Book` JSON 或 `{ "bookUrl": "..." }`，或查询参数 `url` | 删除书籍及其章节/本地正文 |
| POST | `/saveBookProgress` | body: `BookProgress` JSON | 按书名+作者定位书籍并更新进度 |
| POST | `/addLocalBook` | `multipart/form-data`，查询参数 `fileName`（可选）或分片 `filename`；文件分片名 `fileData`（兼容 `file`/`files`） | 上传单本本地书；同名自动追加序号 |
| POST | `/upload` | `multipart/form-data`，一个或多个 `files` 分片 | WiFi 传书多文件上传 |
| GET | `/getReadConfig` | – | Web 阅读界面配置（缓存键 `webReadConfig`） |
| POST | `/saveReadConfig` | 任意文本 | 保存 Web 阅读界面配置；空正文表示删除 |
| GET | `/cover` | `path` | 读取 `Covers` 目录内封面图片（仅文件名，禁止目录穿越） |
| GET | `/image` | `url`（bookUrl）, `path`, `width`（可选） | 透传正文图片字节 |

上传接口返回：

```json
{ "fileName": "示例.txt", "imported": true }
```

`/upload` 返回该对象的数组。`imported=false` 表示文件已落盘但 App 未接入自动导入（或格式不支持）。

### 5.2 书源（BookSourceController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getBookSources` | – | 全部书源（`BookSource` 数组） |
| GET | `/getBookSource` | `url` | 按 `bookSourceUrl` 读取 |
| POST | `/saveBookSource` | body: `BookSource` JSON | 保存单个书源（名称与 URL 必填） |
| POST | `/saveBookSources` | body: `BookSource` 数组 | 批量保存，返回实际保存的数组 |
| POST | `/saveJsSource` | `Content-Type: text/plain; charset=utf-8`，body 为纯 JS 单文件书源脚本，≤ 1 MiB，必须带 `Content-Length`；可选 `openedSourceUrl` | 由 App 注入的 JS 书源导入器解析并保存；未接入时返回失败说明 |
| POST | `/deleteBookSources` | body: `["bookSourceUrl", ...]` 或 `BookSource` 数组 | 删除书源 |
| GET | `/getJsSourceApiTokenRequired` | – | `data` 为布尔值：是否启用了访问令牌保护 |

### 5.3 书源校验（BookSourceCheckController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getBookSourcesForManagement` | `urls`（可选，JSON 字符串数组） | `{ sources, states }`，`states` 为已保存的校验结果 |
| GET | `/getBookSourceCheckStates` | – | `{ states, sessionToken }`，`sessionToken` 非空表示校验进行中 |
| POST | `/startBookSourceCheck` | body: `{ "sources": [BookSource...], "keyword": "可选" }` | 启动批量校验；书源必须与已保存版本一致；校验期间与书源调试互斥 |
| POST | `/stopBookSourceCheck` | body: `{ "sessionToken": "..." }` | 停止当前校验会话 |

校验按「搜索 → 详情 → 目录 → 正文」顺序执行；结果写入 `bookSourceCheckStates` 并更新书源 `respondTime`，不修改分组或备注。

### 5.4 HTTP 日志（HttpLogController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getHttpLogs` | `limit`（1–50，默认 50） | `{ recording, logs }`；`logs` 为最新在前摘要：`id, time, method, url, statusCode, duration, error` |
| GET | `/getHttpLog` | `id` | 单条完整记录（已脱敏）：请求/响应头与正文，正文上限 8 KiB |

- 内存最多保留 50 条，写入时脱敏 `Authorization` / `Cookie` / `Set-Cookie` 等请求头与常见密钥字段；
- `id` 为服务内稳定的整数编号；`recording` 反映当前 App 设置；
- 仅在 App 设置开启「记录 HTTP 日志」后写入；切换开关不会清空已有记录。

### 5.5 替换规则（ReplaceRuleController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getReplaceRules` | – | 全部替换规则 |
| POST | `/saveReplaceRule` | body: `ReplaceRule` 或 `ReplaceRule` 数组 | `id <= 0` 时自动分配；返回保存后的规则数组 |
| POST | `/deleteReplaceRule` | body: `ReplaceRule` / `{ "id": 1 }`，或查询参数 `id` | 删除规则 |
| POST | `/testReplaceRule` | body: `{ "rule": ReplaceRule 或 JSON 字符串, "text": "..." }` | 返回替换后的文本；正则支持 `$1` 分组引用，带超时保护 |

### 5.6 段评（ReviewController，由 App 注入）

| 方法 | 路径 | 参数 |
|---|---|---|
| GET | `/getReviewSummary` | `bookUrl`, `chapterIndex` |
| GET | `/getReviewDetail` | `bookUrl`, `chapterIndex`, `paragraphIndex`, `paraData`, `page`, `cursor` |
| GET | `/getReviewReplies` | 同上 + `reviewId` |
| POST | `/openLegacyReview` / `/runLegacyReview` | body 透传 |

App 未注入段评实现时返回 `isSuccess=false` 的说明，不返回 5xx。

### 5.7 RSS 订阅源（RssSourceController）

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getRssSources` | – | 全部订阅源（按 `customOrder`、名称排序） |
| GET | `/getRssSource` | `url` | 按 `sourceUrl` 读取 |
| POST | `/saveRssSource` | body: `RssSource` JSON | 保存单个订阅源 |
| POST | `/saveRssSources` | body: `RssSource` 数组 | 批量保存 |
| POST | `/deleteRssSources` | body: `["sourceUrl", ...]` 或 `RssSource` 数组 | 删除订阅源 |
| GET | `/getRssArticles` | `sourceUrl`（可选） | `rssArticles` 表中的文章 JSON 数组 |
| GET | `/getRssArticleContent` | `id` | 文章正文（App 注入 `rssArticleContent` 后可用） |

### 5.8 帮助文档

| 方法 | 路径 | 参数 | 说明 |
|---|---|---|---|
| GET | `/getHelpDocs` | – | 18 篇内置帮助摘要：`name, title, summary, uri` |
| GET | `/getHelpDoc` | `name` | 单篇文档 `name, title, uri, markdown` |

## 6. WebSocket（端口 = Web 端口 + 1）

单端点文本消息，按消息内容路由（握手阶段不校验路径；消息需为 JSON 对象）。
启用访问令牌时，每条消息必须携带 `"token":"<令牌>"` 字段（`NWProtocolWebSocket` 监听器不暴露握手路径/请求头，无法在握手阶段鉴权），缺失或错误返回 `{"type":"error","message":"访问令牌无效或缺失..."}`。下表示例省略 `token` 字段。

| 消息 | 响应 | 说明 |
|---|---|---|
| `{"type":"ping"}` | `{"type":"pong","time":<毫秒>}` | 连通性检查 |
| `{"key":"关键词"}` 或 `{"type":"searchBook","key":"..."}` | `{"type":"searchResult","key":...,"sources":N,"books":[SearchBook...],"errors":[...]}` | 并发搜索全部启用且配置了 `searchUrl` 的书源（每批 8 个） |
| `{"tag":"bookSourceUrl","key":"..."}` 或 `{"type":"bookSourceDebug","tag":...,"key":...,"timeoutSec":120}` | `{"type":"debugLog","tag":...,"key":...,"timedOut":false,"lines":["[搜索] ...", ...]}` | 书源调试；`key` 可为关键词、`http(s)://`、`::URL`、`++URL`、`--URL`；与 MCP `debug_source` 共用调试通道 |
| `{"rssTag":"sourceUrl","key":"..."}` 或 `{"type":"rssSourceDebug",...}` | `{"type":"debugLog",...}` | RSS 调试（App 注入 `rssSourceDebug` 后可用） |
| 非法消息 | `{"type":"error","message":"..."}` | 说明错误原因 |

## 7. MCP 服务（Streamable HTTP）

- 地址：`http://<设备IP>:1236/mcp`；请求头需带 `X-Legado-Token: <令牌>`（启用令牌保护时）与 `Content-Type: application/json`；
- 仅 `POST` 处理 JSON-RPC 2.0 消息；无 `id` 的通知返回 `202 Accepted`（空正文）；`DELETE` 返回 `204`；`GET` 返回 `405`（不提供 SSE 流）；
- `initialize` 响应带 `Mcp-Session-Id` 与 `MCP-Protocol-Version`（支持 `2024-11-05` / `2025-03-26` / `2025-06-18`，缺省 `2025-03-26`；服务端无状态，不强制携带会话头）；
- 支持方法：`initialize`、`ping`、`tools/list`、`tools/call`、`resources/list`、`resources/read`、`resources/templates/list`、`logging/setLevel`。

客户端配置示例（Claude Desktop / Cursor 等支持自定义请求头的 MCP 客户端）：

```json
{
  "mcpServers": {
    "legado": {
      "url": "http://<设备IP>:1236/mcp",
      "headers": { "X-Legado-Token": "<设置页中的访问令牌>" }
    }
  }
}
```

### 7.1 13 个工具

| 工具 | 参数 | 说明 |
|---|---|---|
| `save_source` | `source`（JS 脚本原文或 BookSource JSON）, `format?`（`js`/`json`，缺省自动识别） | 保存单个书源；JSON 重复保存保留启用、发现开关、排序、权重、响应时间与未声明时的原分组；带 `mainJs` 的 JSON 必须改用 `format=js` |
| `debug_source` | `url`, `key`, `timeoutSec?`（10–600，默认 120） | 运行书源调试并返回逐步日志；`key` 支持关键词、绝对 URL、`::URL`、`++URL`、`--URL` |
| `list_sources` | `search?` | 列出书源摘要（名称/URL 子串过滤） |
| `get_source` | `url` | 读取书源 JSON（最多 200000 字符） |
| `delete_sources` | `urls: [string]` | 删除一个或多个书源 |
| `get_http_logs` | `limit?`（默认 50，最多 50） | 读取已脱敏 HTTP 日志摘要 |
| `get_http_log` | `id` | 读取单条日志详情（请求/响应正文各 ≤ 8 KiB） |
| `set_http_log_recording` | `enabled: bool` | 开关 HTTP 日志记录并持久化；不清空已有记录 |
| `get_cookies` | `url` | 读取该 URL 所属二级域名合并后的 Cookie（持久层 + 会话层） |
| `set_cookie` | `url`, `cookie` | 合并写入持久层 Cookie（同域名同名覆盖，其余保留） |
| `clear_cookies` | `url` | 清除该二级域名的持久层与系统 Cookie |
| `eval_js` | `js`, `url?`, `timeoutSec?`（5–600，默认 60） | 在书源 JS 环境求值，返回结果、耗时与 `java.log` 输出；绑定 `url` 时只绑定身份，不自动执行 `mainJs`/`jsLib`；脚本 ≤ 1 MiB；与调试共用通道 |
| `check_source` | `urls: [string]`（单批 ≤ 50） | 批量校验书源，保存状态并返回汇总（失败/通过/无法校验/未完成） |

工具错误以 `CallToolResult.isError=true` 返回（不是 JSON-RPC error）；未知工具、缺少 `name` 等协议错误返回 JSON-RPC error `-32602`。

### 7.2 帮助资源

`resources/list` 返回 18 篇内置帮助：

```json
{ "uri": "legado://help/jsHelp.md", "name": "jsHelp", "mimeType": "text/markdown", "description": "Legado 应用内帮助文档：jsHelp" }
```

`resources/read` 接受 `legado://help/<name>.md` 或 `legado://help/<name>`，返回：

```json
{ "contents": [{ "uri": "legado://help/jsHelp.md", "mimeType": "text/markdown", "text": "# ..." }] }
```

不存在的资源返回 JSON-RPC error `-32002`。

### 7.3 错误码

| 码 | 含义 |
|---|---|
| `-32700` | JSON 解析失败（HTTP 400） |
| `-32600` | 非法请求（非单个 JSON 对象、缺少 method、jsonrpc 版本错误） |
| `-32601` | 方法不存在 |
| `-32602` | 参数错误 / 未知工具 |
| `-32002` | 资源不存在 |
| `-32603` | 服务内部错误 |

## 8. 已知限制

- iOS 后台限制：App 进入后台即停止 Web / WebSocket / MCP 监听；设置页提供「保持屏幕常亮」缓解。
- WebSocket 不支持路径路由（`NWProtocolWebSocket` 监听器不暴露握手路径），改由消息体区分类型；搜索为一次性返回全部结果，不流式推送。
- `/mcp` 为无状态 JSON 响应模式，不提供 SSE 推送与 `notifications/*` 服务端推送；`debug_source` / `check_source` 直接返回完整有界日志。
- HTTP 日志仅存于内存，App 重启后清空。
- 段评、RSS 正文/调试、JS 单文件书源解析由 App 层 hook 注入；对应 Phase 模块未接入时相关接口返回明确的「尚未接入」说明。
