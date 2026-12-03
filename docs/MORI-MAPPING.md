# Mori → MagicDD 映射 / Mori → MagicDD Mapping

Mori 上游：**coflyn/Mori**（https://github.com/coflyn/Mori），
**v4.7.0**，GPL-3.0-or-later，JavaScript + Capacitor 客户端媒体下载器。

**v2 做法（2026-12-03 重做）**：本插件**就是 Mori 本身在 Gnoix 里跑**。
插件是一个原生外壳，里面用真正的 Capacitor iOS 桥接托管 Mori 完整的
网页（`public/`，含首页、历史、图库、工具箱、设置与爬虫引擎）。v1
（SwiftUI 重画的简化界面）已被用户明确拒绝并删除。

Upstream Mori: **coflyn/Mori**, **v4.7.0**, GPL-3.0-or-later, a
JavaScript + Capacitor client-side media downloader. **v2 (rebuilt
2026-12-03)**: this plugin **is Mori running inside Gnoix** — a thin
native shell hosting Mori's complete web app on the real Capacitor iOS
bridge. The v1 SwiftUI re-implementation was rejected by the user and
deleted.

## Mori 网页 / The Mori web app

| 项 | 值 |
|---|---|
| 来源 | 上游 `main` 分支的 `public/` + `capacitor.config.json`，构建时由 `scripts/fetch-mori-web.sh` 从 `https://codeload.github.com/coflyn/Mori/tar.gz/refs/heads/main` 拉取；**不提交进仓库** |
| 内容 | 89 个文件，3.9 MB（2026-12-03 的 main）：`index.html`（只引一个 `js/app.js`）、`css/`、`js/`（含 `scrapers/bundle.js`、`modules/`、`ui/`、`i18n/` 12 语言、`downloader/`）、`assets/` |
| 入口 | `MoriWeb/public/index.html`；Capacitor 本地服务（`capacitor://localhost`）提供，`capacitor.js` 由原生层注入，网页本身无构建步骤 |
| bundle.js | `public/js/scrapers/bundle.js`，91,256 字节，sha256 `bc8d1ce25f19bc94baad9fb2cab9d1687af558344d2322e3e7ec3b0a31169b89`（2026-12-03 的 main；main 每天都在变，构建时以拉取到的版本为准，校验方法是文件非空且包含 `__MoriCoreScrapers`，sha256 打印在构建日志里） |
| Mori 版本 | 4.7.0（上游 `package.json` version 字段核实；v4.7.0 release 是 2026-11-28 发布的，比 main 旧，故构建用 main 而不用 tag） |
| 爬虫导出 | `window.__MoriCoreScrapers`（IIFE），18 个 `scrape*` + 5 个 `set*Source` + `scraperFetch` + `createScraperResult`；结果 envelope：成功 `{status: true, result}` / 失败 `{status: false, message, statusCode?}` |

## 原生桥接 / Native bridge design

`MoriWebViewController`（`Sources/MagicDDPlugin/MoriWebViewController.swift`）
是 `CAPBridgeViewController` 的子类（Capacitor iOS 7.6.8，源码已核实）：

1. `instanceDescriptor()` 返回 `InstanceDescriptor(at: <framework>/MoriWeb/public, configuration: <framework>/MoriWeb/capacitor.config.json, cordovaConfiguration: nil)`——该初始化器是公开 API（`NS_SWIFT_NAME init(at:configuration:cordovaConfiguration:)`）。`appStartPath` 留空，桥接默认加载 `index.html`，与 Mori 自己的 iOS 应用一致。
2. `loadView()`（Capacitor 内 final）用 `autoRegisterPlugins=true` 建桥。自动注册读 `Bundle.main/capacitor.config.json` 的 `packageClassList`——`Bundle.main` 是 Gnoix 宿主，没有该文件——所以只注册 4 个内置插件（Http、Console、WebView、Cookies）。
3. `capacitorDidLoad()`（建桥后、页面加载前调用）用 `registerPluginInstance` 显式注册 Mori 网页用到的插件（该方法**没有**自动注册守卫，且会导出插件 JS）。同时接上 `MoriBridgeManager`。
4. `MoriBridgeManager` 的接线放在 `capacitorDidLoad()` 里（通过活着的 web view 的 `configuration.userContentController`），**不是** `webViewConfiguration(for:)` 里——`prepareWebView()` 会在该方法返回后把 configuration 的 userContentController 换成桥接的 delegation controller，在 override 里加的 handler 会被丢掉（已按 Capacitor 7.6.8 源码核实）。

### 注册的原生插件 / Registered native plugins

类名与 JS 名已逐个按 npm 包的 iOS Swift 源码核实（版本见 `package-lock.json`）：

| JS 名（网页用 `window.Capacitor.Plugins.<名>`） | Swift 类 | Swift 模块（pod） | 版本 | 网页用量（`public/js/utils/plugins.js`） |
|---|---|---|---|---|
| `CapacitorHttp` | `CAPHttpPlugin` | Capacitor（内置） | 7.6.8 | `scraperFetch` 回退、`CapacitorHttp.get` |
| `Filesystem` | `FilesystemPlugin` | `CapacitorFilesystem` | 7.1.9 | 下载/图库/历史：`writeFile`、`readFile`、`readdir`、`stat`、`deleteFile`、`downloadFile` 等 |
| `Share` | `SharePlugin` | `CapacitorShare` | 7.0.4 | `Share.share` |
| `Clipboard` | `ClipboardPlugin` | `CapacitorClipboard` | 7.0.4 | `Clipboard.read` / `write` |
| `Haptics` | `HapticsPlugin` | `CapacitorHaptics` | 7.0.5 | 触感反馈 |
| `Network` | `NetworkPlugin`（`@objc(CAPNetworkPlugin)`） | `CapacitorNetwork` | 7.0.4 | 网络状态 |
| `App` | `AppPlugin` | `CapacitorApp` | 7.1.2 | `App.addListener`、`getLaunchUrl` |
| `NativeBiometric` | `NativeBiometricPlugin` | `CapgoCapacitorNativeBiometric` | 7.6.0 | 应用锁：`isAvailable`、`verifyIdentity` |
| `Cookies` / `Console` / `WebView` | 内置 | Capacitor（内置） | 7.6.8 | 自动注册 |

**不注册的**：`Media`（`CapacitorCommunityMedia` 的 iOS 类不实现 `CAPBridgedPlugin`——无 `jsName`/`pluginMethods`，根本注册不了；且 Mori 的 JS 从不调用它的方法，只读 `.url`/`.type` 数据属性；Mori iOS 本身也没有它）；`Toast` / `StatusBar` / `MoriSecurity`（Mori 仓库里没有 iOS 原生实现，JS 全是可选链守卫）。

### `window.MoriMainBridge`（移植）

`MoriBridgeManager`（`Sources/MagicDDPlugin/MoriBridgeManager.swift`）
从 Mori 的 `ios/App/App/AppDelegate.swift` 原样移植：

- `openSnifferBrowser(url)` → 弹出 `MoriSnifferViewController`（同样移植，
  含媒体嗅探脚本、广告域名与媒体扩展过滤）；Done 时把结果 JSON 回调到
  `window.__moriLiveSnifferCallback`。
- `saveToCameraRoll(path)` / `scanMediaFile(path)` → Photos 仅添加权限
  保存；`resolveFileURL` 保持原样的三步查找（`file://` → 绝对路径 →
  沙盒标准目录回退）。
- **不定义 `httpRequestAsync`**：Mori 的 iOS 应用也不定义它；爬虫
  `scraperFetch`（`public/js/scrapers/httpHelper.js`）按
  `MoriMainBridge.httpRequestAsync` → `CapacitorHttp` → `fetch` 的顺序
  回退，与 Mori iOS 完全一致。

### 文件位置 / File locations

Capacitor Filesystem 的 `Directory.Documents` 映射到**宿主 Gnoix 的
Documents 目录**（`FileManager.default.urls(for: .documentDirectory)`，
进程是 Gnoix）。所以下载的文件落在 Gnoix 的文件空间里，可在文件 App
的 Gnoix 目录中找到；这与 Mori iOS（落在 Mori 自己的 Documents）是
同类行为，只是宿主不同。

## 打包与构建 / Packaging & build

- `Podfile`：`platform :ios, '16.0'`；`use_frameworks! :linkage => :static`——
  Capacitor pods **静态链接进** `MagicDDPlugin.framework`，不嵌套
  framework，不用 rpath。Capacitor podspec 把 `native-bridge.js` 声明为
  resource；静态链接时 CocoaPods 把 pod 资源拷进链接目标，
  Capacitor 用 `Bundle(for:)`（即本 framework 的 bundle）加载它。
  （Capacitor iOS 没有 Package.swift，只能走 CocoaPods。）
- `package.json` / `package-lock.json`：钉住 Mori 4.7.0 用的
  `@capacitor/*` 精确版本；CI 先 `npm ci` 再 `pod install`。
- `MagicDDPlugin.xcworkspace` 只在 `pod install` 后存在；打包脚本用
  `-workspace` 构建。不要预先在 pbxproj 里引用 Pods xcconfig——
  `pod install` 会自己加上。
- `scripts/package-plugin.sh` 打包后校验：framework 内必须有
  `MoriWeb/public/index.html`、`MoriWeb/capacitor.config.json`、
  `bundle.js`（非空且含 `__MoriCoreScrapers`）、`native-bridge.js`，
  缺一个就失败。
- `IONFilesystemLib.framework`（CapacitorFilesystem 的动态依赖，插件
  以 `@rpath/IONFilesystemLib.framework` 链接它）打包时拷进插件的
  `Frameworks/` 目录；宿主加载前会预载 `Frameworks/*.framework`
  再 dlopen，缺了它加载会报 Library not loaded（2026-12-03 真机
  首测的教训）。

## 对标说明 / What v2 matches

| Mori 能力 | v2 状态 |
|---|---|
| 首页解析 / 下载、历史、图库、工具箱、设置、嗅探浏览器 | 全部包含——就是 Mori 的网页本身 |
| 18 平台爬虫 | 包含（`bundle.js` 原样） |
| Capacitor 原生插件（Filesystem/Share/Clipboard/Http 等） | 包含（真 Capacitor iOS 层） |
| 语言（12 语言 i18n） | 包含（网页自带，Mori 的 `i18n/`） |
| 后台下载服务、MoriSecurity 原生库、APK 更新、分享菜单原生部分 | 不含——Mori **iOS 版**里本来就没有这些，是 Android 专属；v2 对标 Mori iOS |
| 内置播放器 | Mori 网页自带 player 组件（`js/components/player.js`），走 WKWebView 内联播放 |

## 已知风险 / Known risks

| 风险 | 说明 |
|---|---|
| 第三方下载站改版 / 挂掉 | YouTube 等平台依赖 Ytmp3.gg 之类站点；一改版解析就失败，直到上游发新版并重新打包插件。插件修不了，只能诚实报错。 |
| 上游 bundle.js 是压缩黑盒 | 内部逻辑不可审计；上游可能在不通知的情况下改行为。缓解：构建时校验 `__MoriCoreScrapers` 存在。 |
| 静态链接资源去向 | `native-bridge.js` 依赖 CocoaPods 把 pod resources 拷进 framework；若某版 CocoaPods 改了行为，桥接会起不来——打包脚本已校验该文件存在。 |
| 插件注册时机 | `registerPluginInstance` 必须在 `capacitorDidLoad()` 里调（建桥后、页面加载前）；网页的 `syncCapacitorPlugins()` 还会在 DOMContentLoaded / deviceready / 50/200/1000ms 后再同步一次，有容错。 |
| `Bundle.main` 不是插件 | 自动注册读 `Bundle.main` 的 `capacitor.config.json`；宿主没有它，所以只靠显式注册——新增插件必须在 `capacitorDidLoad()` 里手动加，不能只改 Podfile。 |
| Filesystem 路径是宿主的 | 下载落到 Gnoix Documents，不是插件隔离目录；用户在文件 App 里找得到，但不要以为它们在插件自己的沙盒里。 |
| 宿主重签 | 宿主加载插件时递归重签；v2 比 v1 多了一个私有依赖 `Frameworks/IONFilesystemLib.framework`，同样在递归重签与加载前预载的范围内（宿主 `ModulePluginLoader` 明确支持插件自带私有 `Frameworks/*.framework`）。 |
| 第三方站点的内容合规 | 爬虫调的是第三方站；下载受版权保护的内容由用户自行负责，插件不做 DRM 与版权判断。 |
