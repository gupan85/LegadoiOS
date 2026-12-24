# 阅读 · Legado iOS

以 [Legado（Android）](https://github.com/LegadoTeam/legado) 为蓝本的 iOS 原生实现。
使用 SwiftUI + UIKit，规则引擎、文字排版、存储与网络层都用 Swift 重写；界面与交互按 iOS 的习惯重做，而不是套 WebView。

**[安装到自己的 iPhone → INSTALL.md](INSTALL.md)**

[原版 Legado（Android）仓库](https://github.com/LegadoTeam/legado) · [设计文档](docs/legado-ios-design.md) · [Android 功能清单](docs/legado-android-feature-list.md) · [截图存档](docs/screenshots)

> [!NOTE]
> 这是非官方的个人移植项目，与 Legado 官方团队无关。App 不内置任何书源或版权内容；书源、订阅源和书籍由用户自行导入。请遵守当地法律，并尊重原作者与书源的许可。

> [!IMPORTANT]
> **本项目仅供学习，无 iOS 签名，请勿商用。** 仓库不提供已签名安装包或 App Store 分发；如需在 iPhone 上运行，请按 [INSTALL.md](INSTALL.md) 使用自己的 Apple ID 自签。

<p align="center">
  <img src="docs/screenshots/phase-8/107-imported-formats.png" width="31%" alt="书架：TXT / EPUB / PDF / MOBI / UMD 本地书" />
  <img src="docs/screenshots/phase-3/04-reader-light.png" width="31%" alt="文字阅读器" />
  <img src="docs/screenshots/phase-9/119-phase9-theme-archive-exported.png" width="31%" alt="主题导入导出" />
</p>

## 功能

- **书源与找书**：JSON 书源导入/导出/分组/启停/校验/调试；书源规则引擎覆盖 CSS、XPath、JSONPath、`@JS:` / `@webjs:`、`@put` / `@get`、正则替换、多段链式规则和 JS 单文件书源；多源搜索、发现、详情、目录、正文、精确搜索、批量正文，搜索结果可过滤、刷新与分页。
- **原生阅读器**：CoreText 自绘排版与仿真纸页卷曲；目录、书签、进度、高亮规则/手动标注、笔记、书内搜索、替换净化、段落模式；支持日间 / 夜间 / 墨水屏主题、主题包导入导出、多套 App 图标、底部皮肤与 iPad 键盘快捷键。
- **本地书籍**：TXT、EPUB、PDF、MOBI / AZW3 / AZW / PRC、UMD 导入与阅读；EPUB 多级目录、PDF 缩放/大纲/页码、手机与 iPad 布局。
- **书架**：分组、排序、批量管理、继续阅读、本地/网络来源混排；同一本书按书名 + 作者去重，书籍详情页可换源；本地书支持导入、删除与进度保存。
- **订阅与规则**：RSS / Atom / JSON Feed，订阅源管理、文章阅读、收藏、阅读记录、规则订阅；字典规则与选词查词，TXT 目录规则管理，WebView 登录与 Cookie 同步。
- **听书与朗读**：系统 TTS 与 HTTP TTS；句子/段落队列、原页朗读高亮、跟随翻页、定时、后台音频、锁屏/耳机远程控制与 HTTP TTS 缓存。
- **缓存与数据**：章节缓存、自动缓存、缓存管理；TXT / EPUB 导出；本地加密备份与恢复；WebDAV 备份/进度同步；自动任务（Cron）、Cookie 与书源变量。
- **工具**：局域网 Web 书架 / WiFi 传书 / WebSocket / MCP 服务（默认关闭，令牌保存在 Keychain）、HTTP 与诊断日志、帮助中心、检查更新、隐私清单。

更详细的已做项与已知限制见 [设计文档](docs/legado-ios-design.md) 和以下验收记录：
[Phase 0](docs/phase-0-checklist.md) ·
[Phase 1](docs/phase-1-checklist.md) ·
[Phase 2](docs/phase-2-checklist.md) ·
[Phase 3](docs/phase-3-checklist.md) ·
[Phase 4](docs/phase-4-checklist.md) ·
[Phase 5](docs/phase-5-checklist.md) ·
[Phase 6](docs/phase-6-checklist.md) ·
[Phase 7](docs/phase-7-checklist.md) ·
[Phase 8](docs/phase-8-checklist.md) ·
[Phase 9](docs/phase-9-checklist.md) ·
[Phase 10](docs/phase-10-checklist.md)。

## 技术栈

| 层 | 实现 |
|---|---|
| 界面 | SwiftUI 为主，UIKit 互操作（分页容器、阅读页排版、编辑菜单） |
| 文字排版 | CoreText 行级分页，`UIPageViewController` 纸页卷曲 |
| 规则 | JavaScriptCore 桥接、SwiftSoup、Fuzi / libxml2、正则与 XPath |
| 存储 | SQLite3 + FTS5（自研轻量封装），Keychain，UserDefaults |
| 本地服务 | Network.framework HTTP / WebSocket，MCP |
| 文件与压缩 | ZIPFoundation、PDFKit、自研 EPUB / MOBI / UMD 解析 |
| 测试 | Swift Testing 单元测试 + XCTest / XCUITest（iPhone 17 Pro Max 模拟器） |
| 工具链 | Xcode 27.x、xcodegen、Swift 6，最低 iOS 26.0 |

工程由 9 个本地 Swift Package 组成：`LegadoCore`、`LegadoStorage`、`LegadoNetwork`、`LegadoRuleEngine`、`LegadoUI`、`LegadoReader`、`LegadoPlayback`、`LegadoTransfer`、`LegadoWebService`；App 层在 `LegadoiOS/App`。

## 构建

```bash
git clone <你 fork 后的仓库地址>
cd LegadoiOS
xcodegen generate          # 可选：仓库自带生成好的 LegadoiOS.xcodeproj
open LegadoiOS.xcodeproj
```

在 Xcode 中选择模拟器或真机后 Run。**真机安装、免费 Apple ID 签名、开发者模式与常见报错见 [INSTALL.md](INSTALL.md)。**

在模拟器上运行测试：

```bash
xcodebuild test \
  -project LegadoiOS.xcodeproj \
  -scheme LegadoiOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' \
  CODE_SIGNING_ALLOWED=NO
```

部分 UI 用例以 440×956 的 iPhone 17 Pro Max 布局为基准；更多测试范围与命令见 [docs/phase-0-checklist.md](docs/phase-0-checklist.md) 与 [docs/phase-3-checklist.md](docs/phase-3-checklist.md)。

## 目录结构

```text
.
├── LegadoiOS/
│   ├── App/                 # SwiftUI / UIKit App 层（Features、Services、Resources）
│   ├── Packages/            # 9 个本地 Swift Package
│   ├── Tests/               # App 单元测试与 XCUITest
│   ├── project.yml
│   └── LegadoiOS.xcodeproj  # 由 xcodegen 生成，可直接用 Xcode 打开
├── docs/                    # 设计文档、逐 Phase 验收、性能基线与截图
├── reverse/                 # Android 源码对照与逆向分析记录（不参与构建）
├── INSTALL.md
├── README.md
└── LICENSE
```

构建输出、Xcode 用户数据、SwiftPM 缓存、签名/归档文件等已被 `.gitignore` 排除。

## 已验证与已知限制

Phase 0–10 已完成，核心路径有单元测试与 XCUITest 覆盖；完整回归在 iPhone 17 Pro Max 模拟器上通过，逐阶段结果见上面的 checklist。以下真机/外部环境项目仍以手动验证为准：

- 真实 WebDAV 服务的部分自动同步开关、真机 BGTaskScheduler 调度；
- 部分真实订阅站点、真机后台朗读/锁屏控制/来电中断、iPad 硬件键盘；
- 真实 MCP 客户端与同网段浏览器、VoiceOver 全路径、真机 Instruments 性能基线。

本项目不是 App Store 分发版本，需要自行用 Xcode 安装；未在越狱设备上测试。书源规则不可能与 Android 版逐条完全一致，未覆盖的 JS API 或站点改版会导致个别源失败。

## 许可证

与上游 Legado 相同，本项目按 **GNU General Public License v3.0 (GPL-3.0)** 发布，完整文本见 [LICENSE](LICENSE)。
Legado 的名称与上游源码归其原作者和贡献者所有；第三方依赖（SwiftSoup、Fuzi、ZIPFoundation 等）及随仓库分发的资源按其各自许可使用。
