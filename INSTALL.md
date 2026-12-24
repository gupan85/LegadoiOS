# 在 iPhone 上安装

本项目还没有上架 App Store，安装方式是用 Mac 上的 Xcode 从源码构建，再直连 iPhone 安装。**不需要付费的 Apple Developer 账号**，普通 Apple ID 的免费 Personal Team 就够自用；免费签名的有效期以 Apple 的规则为准（通常约 7 天，到期后从 Xcode 重新 Run 一次即可）。

## 准备

- 一台 Mac，安装 **Xcode 27.x**（项目在 Xcode 27.3 / iOS 27.3 SDK 上验证）；首次打开 Xcode 时让它完成组件安装。
- 一台运行 **iOS 26.0 或更高版本**的 iPhone。
- 一根数据线；第一次构建需要网络下载 Swift Package 依赖。
- 一个 Apple ID。在 Xcode 菜单 **Xcode → Settings… → Accounts → +** 里登录即可创建 “Personal Team”。
- 如果仓库里没有 `LegadoiOS/LegadoiOS.xcodeproj` 或改过 `project.yml`，先安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（验证版本 2.46.0）并生成工程：

  ```bash
  cd LegadoiOS
  xcodegen generate
  ```

  仓库随附的 `LegadoiOS.xcodeproj` 可直接使用，不重新生成也可以。

## 1. 打开工程并配置签名

1. 双击打开 `LegadoiOS/LegadoiOS.xcodeproj`。
2. 左侧 Project Navigator 最上方选中 **LegadoiOS** 项目，再在 `TARGETS` 中选择 **LegadoiOS**。
3. 打开 **Signing & Capabilities** 标签：
   - 勾选 **Automatically manage signing**。
   - **Team** 选你的 *Personal Team*（显示你的 Apple ID）。
4. 如果提示 Bundle Identifier 已被占用 / 注册失败，把 **Bundle Identifier** 改成你的唯一 ID，例如 `com.yourname.legadoios`。如需同时跑测试，把另外两个 target 的 ID（默认 `app.legado.ios.tests`、`app.legado.ios.uitests`）改成相同前缀。
5. Xcode 会自动生成 provisioning profile。仓库默认没有填 Team ID；如果 Xcode 修改了 `project.pbxproj` 的签名设置，**不要把个人 Team ID 提交回仓库**。

> 如果之后再次运行 `xcodegen generate`，Xcode 里手选的 Team 会被清空，需要重新选一次。可以不修改 `project.yml` 的 `DEVELOPMENT_TEAM`，在 Xcode 里选即可。

## 2. 让 iPhone 能被 Xcode 安装

1. 用数据线连接 iPhone 和 Mac，**解锁 iPhone**，在弹窗里点 **信任此电脑**，并输入锁屏密码。
2. 在 iPhone 上打开 **设置 → 隐私与安全性 → 开发者模式**，打开并重启；重启后再确认一次。
   - 如果找不到「开发者模式」：确保系统 ≥ iOS 16，并先用 Xcode 尝试向这台手机安装一次，入口通常就会出现。
3. 回到 Xcode，等待顶部的运行目标出现你的 iPhone；如果没有，检查数据线（换一根支持数据传输的线）、在 **Window → Devices and Simulators** 中确认设备已连接，或在 Xcode → Settings → Platforms 安装对应的 iOS 支持组件。

## 3. 构建并安装

1. 在 Xcode 顶部工具栏的运行目标中选择你的 iPhone（不要选模拟器）。
2. 点击 **Run ▶**（`⌘R`）。第一次会编译并部署，等进度条跑完。
3. 如果 iPhone 上提示 **“未受信任的开发者”**，打开 **设置 → 通用 → VPN 与设备管理 → 开发者 App → 你的 Apple ID → 信任**，然后回桌面打开「阅读」。
4. 首次启动同意页面后进入 App。App 不内置书源：到「书源管理」导入你自己的书源 JSON，或到「书架」/「发现」导入本地书籍（TXT、EPUB、PDF、MOBI、AZW3、UMD 等）。

## 4. 可选：局域网功能

「我的 → Web 与 MCP 服务」是本地局域网的 Web 书架 / 传书 / MCP 功能，默认关闭。打开时 iOS 会询问 **本地网络** 权限；必须允许，否则浏览器或 MCP 客户端连不上。它只应在一台你信任的 Wi-Fi 上、按需临时开启；访问令牌保存在本机 Keychain，不会写入备份。

## 常见问题

| 现象 | 处理 |
|---|---|
| **Failed to register bundle identifier / 标识符已被占用** | 将 3 个 target 的 Bundle Identifier 改成带你自己名字的唯一值，稍等片刻让 Apple 端同步后再试。 |
| **No profiles for … were found** | 确认已选 Team，且 **Automatically manage signing** 已勾选；必要时 `Product → Clean Build Folder` 后重试。 |
| **Your device is not supported** 或 App 无法打开 | 确认 iPhone 系统 ≥ iOS 26.0，且 Xcode 与 iOS 版本匹配。 |
| **开发者模式已关闭 / Developer Mode disabled** | 在「设置 → 隐私与安全性 → 开发者模式」打开并重启。 |
| **Untrusted Developer** | 按上面第 3 节第 3 步在「VPN 与设备管理」里信任。 |
| **安装后过几天打不开** | 免费 Apple ID 的开发签名过期了（通常 7 天）。把手机连回 Mac，在 Xcode 再点一次 Run；付费开发者账号的签名有效期更长。 |
| **无法识别 iPhone / 一直转圈** | 换数据线、换 USB 口、确认已解锁并信任电脑；在 Devices and Simulators 里查看设备状态。无线安装需要设备先用数据线配对成功，且同一 Wi-Fi。 |
| **局域网地址打不开 / MCP 连接失败** | 检查「本地网络」权限、iPhone 与访问设备是否同一 Wi-Fi，以及服务里的端口与访问令牌。 |

## 只跑模拟器（不需要签名）

1. 在 Xcode 顶部选中任意 iOS 26+ 模拟器（UI 回归建议选 **iPhone 17 Pro Max**）。
2. 点 Run。
3. 或在终端运行：

   ```bash
   cd LegadoiOS
   xcodebuild test \
     -project LegadoiOS.xcodeproj \
     -scheme LegadoiOS \
     -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' \
     CODE_SIGNING_ALLOWED=NO
   ```

不要同时跑 `swift test` 和 `xcodebuild test`（测试会共享临时数据库路径）。各 Phase 的测试和验收记录在 [`docs/`](docs/) 下。

## 我不想自己编译

如果只是在自己的设备上试用，请向构建者索取对应你设备可用的 IPA/安装方式；**一个未包含你的设备 UDID 的普通 IPA 不能直接安装到你的 iPhone**（TestFlight/App Store 分发需要相应的开发者账号和审核流程）。本项目仓库不提供预编译 IPA。
