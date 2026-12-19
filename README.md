# VelaIPA

[![Build](https://github.com/qiusan108/VelaIPA/actions/workflows/build-ios.yml/badge.svg)](https://github.com/qiusan108/VelaIPA/actions/workflows/build-ios.yml)
[![Latest release](https://img.shields.io/github/v/release/qiusan108/VelaIPA)](https://github.com/qiusan108/VelaIPA/releases/latest)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple)](https://github.com/qiusan108/VelaIPA)
[![MIT License](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

VelaIPA 是一个面向 iPhone / iPad 的原生 SwiftUI 工具，用来从用户提供的网页分发流程中识别 OTA 清单、IPA 下载入口和 TestFlight 公开邀请，并在本地检查、保存与导出安装包。

当前版本：**0.4.0** · 最低系统：**iOS 17** · 无第三方运行时依赖。

**English:** VelaIPA is a native SwiftUI utility for inspecting web-delivered iOS distribution flows. It detects OTA manifests, direct IPA links, `itms-services` URLs and public TestFlight invitations, then validates and exports packages locally on the device.

> VelaIPA 不是签名、重签名或破解工具。它只能读取网站已经交付给当前网页会话的入口，不能绕过付费、设备登记、服务器签名、DRM 或 TestFlight 的分发边界。

## 0.4.0 · 26

- 浏览器新增标签使用独立临时会话，前台下载保留来源标签的 WebKit 上下文。解析仅在当前批次复用同地址、同来源的成功探测结果。
- 资料库支持列表和网格。点右上角「…」→「恢复未收录的 IPA」可重新检查 Packages 下缺失索引的文件，不移动或删除原件。
- 公开直链后台下载检查响应长度，暂时性故障最多重试两次，由系统在至少 5 秒、30 秒后调度。

## 0.3.0

- 五栏导航、多标签和可选历史、本地导入与 SHA-256 去重。签名资源标志不代表签名有效。
- 公开 HTTPS 直链可单独选系统后台任务，任务地址保存在本机，移除任务即删除记录。网页会话仍使用 WebKit。分享扩展复制网页地址后在首页粘贴。

## 0.2.1

- 合并同一批次中相同的清单请求，保留路径和签名差异。区分空清单、网页响应和缺少安装包等情况。
- 支持暂停及本次运行内尝试续传，取决于 WebKit 返回的断点和服务器支持。可选择从头下载。

## 0.2.0

- 网页内查看结果和下载，下载页支持本次运行内的顺序排队、移除和失败重试。
- 安装包按名称、版本、Bundle ID、SHA-256 检索，支持排序和筛选容量统计。

## 下载

- 在 [GitHub Actions](https://github.com/qiusan108/VelaIPA/actions/workflows/build-ios.yml) 选择对应版本的成功构建，在 Artifacts 下载并解压得到 `VelaIPA-v0.4.0-unsigned.ipa`。
- SHA-256 见同一构建产物中的 SHA256.txt。
- Release 中提供的是**无签名构建**，不能直接安装；需要使用者拥有合法可用的签名方式。
- 希望自行检查或修改时，请直接从源码构建。

## 功能

- 识别网页地址、IPA 直链和 `itms-services` OTA 安装链接。
- 解析 XML / 二进制 plist，并只选择 `software-package`。
- 保留签名 URL 的转义、参数顺序、重复参数和 `+` 字符。
- 提供内置 WKWebView，观察动态 DOM、安装跳转、小型 fetch / XHR 响应与下载响应。
- 支持部分必须在网页中操作后才出现入口的分发流程。
- 将网站生成的原始描述文件交给 iOS，并保持当前网页会话等待后续状态。
- 识别 TestFlight 公开邀请的应用名与可用状态；不会把 TestFlight 链接伪装成 IPA。
- 下载前检查 ZIP 文件头，下载后检查 IPA 结构、主应用信息和主可执行文件条目。
- 本地保存 SHA-256、包标识、版本和大小，并支持系统分享与删除。
- 诊断日志默认脱敏，不记录查询值、Cookie、Authorization、请求正文或设备标识。

## 明确边界

VelaIPA 不提供以下能力：

- 从 TestFlight 提取 IPA。
- 自动登记设备或读取系统 MDM 命令通道。
- 自动安装描述文件、签名或重签名。
- 绕过网站登录、付费、风控或服务器端签名。
- DRM 解密、ZIP64、大于约 4 GiB 的 IPA、网页会话任务的跨启动续传。
- 全系统抓包或自动读取其他应用会话。

当网站只在设备登记或服务器签名完成后才生成安装包时，VelaIPA 无法提前取得尚未交付的文件。结构检查与 SHA-256 也不证明文件来源可信、签名有效或一定能运行。

## 使用

1. 在“识别”页粘贴分发页、OTA 链接或 IPA 地址。
2. 先点“开始识别”。如果页面需要交互，改用“在内置浏览器中继续”。
3. 在网页中完成站点自己的合法流程；VelaIPA 会继续观察新出现的入口。
4. 核对来源域名后下载。检查通过的文件会进入“安装包”页。
5. 使用系统分享保存文件或交给你自己的签名工具。

如果地址已经过期，请重新打开分发页并重新识别，不要持续重试旧的签名链接。

## 编译

### Xcode

1. 使用 Xcode 16 或更高版本打开 `VelaIPA.xcodeproj`。
2. 选择 `VelaIPA` scheme。
3. 连接设备，在 Signing & Capabilities 中选择自己的 Team，并按需修改 Bundle Identifier。
4. 选择设备后运行。

无签名设备构建：

```bash
xcodebuild build \
  -project VelaIPA.xcodeproj \
  -scheme VelaIPA \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/device \
  CODE_SIGNING_ALLOWED=NO
```

### GitHub Actions

仓库内的 `Build VelaIPA` 工作流会执行测试、模拟器构建和 iPhoneOS Release 构建，并生成 `VelaIPA-v0.4.0-unsigned.ipa`。

`unsigned` 表示 IPA 未签名，不能直接视为 TestFlight 或 App Store 安装包，仍需使用者拥有合法可用的签名方式。

## 测试

本地环境需要 Node.js 18+、Python 3.10+、C 编译器和 zlib 开发库：

```bash
node --test Tests/*.test.cjs
python3 -m unittest discover -s Tests -p 'test_*.py' -v
```

完整的 Swift 与 iOS 模拟器测试由 Xcode 或 GitHub Actions 执行：

```bash
xcodebuild test \
  -project VelaIPA.xcodeproj \
  -scheme VelaIPA \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO
```

## 隐私与安全

应用不包含统计 SDK、广告 SDK 或 VelaIPA 自有后端。网页会像普通浏览器一样直接与用户打开的站点通信；下载的 IPA 和元数据保存在应用本地。详细说明见 [PRIVACY.md](PRIVACY.md)。

只应打开你信任或有权测试的链接。未知分发页仍可能追踪访问、诱导安装描述文件或提供恶意文件；VelaIPA 的结构检查不能替代来源验证和签名验证。

## 项目结构

- `VelaIPA/Core`：链接规则、受限网络读取、清单与描述文件分析、本地存储。
- `VelaIPA/Web`：WKWebView 会话、动态入口观察和下载。
- `VelaIPA/UI`：识别、浏览器与安装包界面。
- `VelaIPA/Native`：受限 ZIP / IPA 结构检查。
- `Tests`：Swift、JavaScript 与原生 ZIP 回归测试。
- `scripts/demo_server.py`：只用于本地合成测试的演示服务器。

## 贡献与许可

提交改动前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。项目采用 [MIT License](LICENSE)。
