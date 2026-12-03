# MagicDD — 魔力

> Gnoix 插件：把 Mori 本身装进 Gnoix——Mori 真正的网页界面跑在插件里，
> 界面与功能和 Mori 一模一样：解析、下载、历史、图库、工具箱、设置。
>
> A Gnoix plugin that runs Mori itself inside Gnoix: Mori's real web app
> hosted in the plugin, so the interface and every feature are identical
> to Mori — resolve, download, history, gallery, toolbox, settings.

**状态 / Status：v2（真实网页版），CI 已编出，真机验证进行中。**
2026-12-03 真机首测加载失败（dlopen，缺 IONFilesystemLib.framework），
本批次已把该库打进插件的 `Frameworks/` 目录，待新包编出后重测。

> v1 是一个 SwiftUI 重画的简化界面，用户已明确拒绝（“小孩子玩泥沙的
> 东西”）。v2 完全重做：插件只是一个原生外壳，里面跑的就是 Mori 的
> 网页（`public/`），配真正的 Capacitor iOS 原生层。

---

## 目录 / Contents

- [它是什么 / What it is](#它是什么--what-it-is)
- [来源与许可 / Credit & license](#来源与许可--credit--license)
- [诚实说明 / Honest limits](#诚实说明--honest-limits)
- [安装 / Install](#安装--install)
- [构建 / Build](#构建--build)
- [宿主契约 / Host contract](#宿主契约--host-contract)
- [仓库结构 / Layout](#仓库结构--layout)
- [验证状态 / Verification status](#验证状态--verification-status)

---

## 它是什么 / What it is

Gnoix（https://github.com/iSkyJIE/Gnoix）的一个外部插件模块。模块打开后
就是 Mori：首页粘贴链接解析 18 个平台的媒体并下载，历史、图库、工具箱、
设置都在里面——因为那**就是** Mori 的网页，不是仿品。

- 界面与功能 = Mori 本身：`MoriWeb/public/`（上游 `main` 分支原样，
  构建时由 `scripts/fetch-mori-web.sh` 拉取，见
  [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)）。
- 原生层 = 真正的 **Capacitor iOS 7.6.8**（静态链接进插件 framework），
  插件注册 Mori 网页用到的原生插件：Filesystem、Share、Clipboard、
  Haptics、Network、App、NativeBiometric；CapacitorHttp / Cookies /
  Console / WebView 是 Capacitor 内置的。
- `window.MoriMainBridge`（嗅探浏览器、保存到相册）从 Mori 的 iOS
  `AppDelegate.swift` 原样移植。
- 下载保存位置：Capacitor Filesystem 的 `Directory.Documents` 映射到
  **宿主 Gnoix 的 Documents 目录**——下载的文件落在 Gnoix 的文件空间里，
  可在文件 App 的 Gnoix 目录中找到。

引擎映射与移植边界见 [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)。

## 来源与许可 / Credit & license

- 界面与爬虫引擎来自 **[Mori](https://github.com/coflyn/Mori)**（coflyn，
  JavaScript + Capacitor 客户端媒体下载器，v4.7.0）。本插件**就是**
  Mori 的网页 + Mori 的 iOS 原生桥接，装进 Gnoix 插件外壳里跑。
- **许可：GPL-3.0-or-later**（见 [LICENSE](LICENSE)，与 Mori 相同，
  从上游原样复制）。Mori 是 GPL 授权，本插件作为衍生作品同样以
  GPL-3.0-or-later 发布。
- **品牌**：插件在 Gnoix 里的模块名是**魔力 / MagicDD**（模块 id
  `com.gnoix.plugin.magicdd`），但网页界面本身保持 Mori 原样（界面
  完全一样是本插件的要求，见上）。README 与仓库署名 Mori 为来源。

## 诚实说明 / Honest limits

- **第三方下载站会坏**：YouTube 等平台走 Ytmp3.gg 之类的第三方下载站，
  不是官方接口。第三方站点一改版或一挂，解析就失败，只能等上游 Mori
  发新版，重新打包插件（网页随构建时拉取的上游 `main` 走）。
- **`bundle.js` 是压缩过的黑盒**：上游源码不在仓库里（minified，
  约 91 KB）。插件只调用它暴露的 `__MoriCoreScrapers.scrape*` 函数，
  不改它的内部逻辑。
- **不支持登录 / Cookie / 年龄限制绕过**；需要登录才能看的内容按爬虫
  返回的失败原样报错。
- **无 DRM**：受 DRM 保护的内容无法下载。
- **仅前台下载**：Mori iOS 本身没有后台下载服务，插件同样没有。
- **对标 Mori iOS 版**：Android 专属功能（后台下载服务、MoriSecurity
  原生库、APK 更新等）在 Mori iOS 版里本来就没有，插件也不含。
- **下载落在宿主 Documents**：见「它是什么」；不在插件自己的隔离目录。

## 安装 / Install

1. 用下面的构建步骤产出 `MagicDD-4.7.0.gnoixplugin.zip`，解压得到
   `MagicDD.gnoixplugin` 目录。
2. 把该目录放进 Gnoix 的插件目录：**文件 App → Gnoix → Plugins**
   （或用宿主的插件导入功能导入 zip）。
3. **重启 Gnoix**。宿主启动时扫描 `Documents/Plugins`，用宿主证书递归重签
   后 `dlopen` 加载；入口类注册成功后模块出现在 Tab 栏。
4. 插件管理页可单独启用 / 禁用本插件（改动需重启生效）。

插件清单 `manifest.json`：id `com.gnoix.plugin.magicdd`，apiVersion `1`，
入口类 `MagicDDPluginEntry`，版本 `4.7.0`。更新地址指向本仓库的
GitHub Releases（`https://api.github.com/repos/iSkyJIE/MagicDD_Plugin/releases/latest`），
宿主的 `PluginUpdateService` 支持该格式。

## 构建 / Build

### 只验证核心（Linux / macOS，无需 Xcode）

纯 Swift 核心 `MagicDDCore` 不依赖宿主、不依赖 SwiftUI，可直接跑测试
（v2 里它不再被插件使用，仅作为独立的解析/平台判定库保留并持续验证）：

```bash
bash scripts/build-core-linux.sh   # swift build + swift test
```

### 完整插件（需要 macOS + Xcode + Gnoix 仓库）

```bash
npm ci                            # 装 Capacitor（版本见 package-lock.json）
pod install                       # 生成 MagicDDPlugin.xcworkspace，静态链接 Capacitor pods
bash scripts/fetch-mori-web.sh    # 拉取 Mori 网页 public/ + capacitor.config.json 到 MoriWeb/
GNOIX_PATH=<含 GnoixPluginKit.framework 的目录> bash scripts/package-plugin.sh
# 产物：build/MagicDD.gnoixplugin/ 与 build/MagicDD-4.7.0.gnoixplugin.zip
```

构建产物**不签名**（`CODE_SIGNING_ALLOWED=NO`）；宿主加载外部插件时
会用宿主证书重签，这是宿主 `ModulePluginLoader` 的既有行为。

打包时还会把 CapacitorFilesystem 的动态依赖
`IONFilesystemLib.framework` 一起放进插件的 `Frameworks/` 目录（宿主
加载前会预载它；缺了它插件加载会报 dlopen 失败，2026-12-03 真机首测
的教训）。

也可以用 GitHub Actions：`.github/workflows/build.yml` 在 macOS runner 上
依次做 `npm ci`、`pod install`、检出 Gnoix 并编译 PluginKit、
`fetch-mori-web.sh`、打包插件并上传 artifact（保留 14 天）；
Linux job 只跑 `MagicDDCore` 测试。

> 注意：插件须与宿主用相同或兼容的 Swift 工具链编译（Swift 无稳定 ABI）。
> 若宿主升级 Xcode / Swift 版本后加载失败，先用同版本工具链重新打包。

## 宿主契约 / Host contract

按 Gnoix 宿主源码核实（`Gnoix/PluginHost/ModulePluginLoader.swift`、
`PluginKit/Contract/*`、`PluginKit/Plugin/*`，2026-12-03 核对）：

| 契约项 | 本插件 |
|---|---|
| 契约版本 `ModulePluginLoader.apiVersion` | `1`（manifest `apiVersion: 1`，Info.plist `GnoixPluginAPIVersion: 1`） |
| 插件形态 | 目录 `.gnoixplugin`：`manifest.json` + `MagicDDPlugin.framework/MagicDDPlugin` |
| 入口 | `@objc(MagicDDPluginEntry)`，实现 `GnoixPluginEntryPoint`，`register()` 调 `ModuleRegistry.shared.register(...)` |
| 模块 id | `com.gnoix.plugin.magicdd`（须与 manifest id 一致，加载器按此校验） |
| 模块协议 | `GnoixModule`：descriptor（order 10，图标 `arrow.down.circle`）、能力 `largeCache` |
| 根视图 | SwiftUI `UIViewControllerRepresentable` 托管 `MoriWebViewController`（Capacitor WKWebView 填满模块区域） |
| 服务来源 | 只用注入的 `GnoixModuleContext`（logger 记日志）；网页的网络/文件/分享全部走 Capacitor 原生插件，不用宿主单例 |
| iOS 要求 | iOS 16+ |

## 仓库结构 / Layout

```
MagicDD_Plugin/
├── manifest.json                  # 插件清单（id / apiVersion / entryClass / updateURL）
├── GnoixPlugin-Info.plist       # framework 内嵌清单模板（GnoixPlugin* 键）
├── Podfile / package.json / package-lock.json  # Capacitor iOS 依赖（npm ci + pod install）
├── MagicDDPlugin.xcodeproj/       # 完整插件 framework 工程（需 Xcode + GnoixPluginKit + Pods）
├── MoriWeb/                       # 构建时生成（不提交）：Mori public/ + capacitor.config.json
│   ├── public/                    # Mori 真正的网页（index.html + css + js，89 文件，3.9 MB）
│   └── capacitor.config.json      # Mori 的 Capacitor 配置（appId com.mori.downloader）
├── Package.swift                  # 仅 MagicDDCore + 测试（Linux/macOS 可跑）
├── Sources/
│   ├── MagicDDCore/               # 纯 Swift 核心（解析/平台判定/文件名/版本比较），v2 仅保留验证
│   └── MagicDDPlugin/             # 宿主插件层（import GnoixPluginKit + Capacitor）
│       ├── MagicDDPluginEntry.swift   # @objc 入口类
│       ├── MagicDDModule.swift       # GnoixModule 实现 + MoriWebView SwiftUI 托管
│       ├── MoriWebViewController.swift # CAPBridgeViewController 子类：指向 MoriWeb，注册原生插件
│       ├── MoriBridgeManager.swift   # window.MoriMainBridge（移植自 Mori AppDelegate）
│       └── MoriSnifferViewController.swift # 嗅探浏览器（移植自 Mori AppDelegate）
├── Tests/
│   └── MagicDDCoreTests/          # XCTest（无网络）+ Fixtures/
├── scripts/
│   ├── build-core-linux.sh        # swift build + swift test
│   ├── fetch-mori-web.sh          # 拉取 Mori 网页 + 校验 bundle.js
│   └── package-plugin.sh          # xcodebuild（workspace）打包 .gnoixplugin
├── .github/workflows/build.yml    # macOS 打包 + Linux 核心测试
└── docs/
    └── MORI-MAPPING.md            # Mori 映射表（真实网页 + Capacitor 桥接设计 / 风险）
```

## 验证状态 / Verification status

- [x] 宿主契约已按 Gnoix 源码核实（2026-12-03）：apiVersion、manifest 字段、
  入口协议、模块协议、context 字段、播放器注册表、语言管理器。
- [x] Mori 网页已按上游 clone 核实（2026-12-03）：`public/` 89 文件
  3.9 MB，`index.html` 只引一个 `js/app.js`，`bundle.js` 91,256 字节，
  sha256 `bc8d1ce2…`（见 [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)）；
  18 个 `scrape*` 函数、结果 envelope、`__moriDeps` 依赖面。
- [x] Capacitor iOS 7.6.8 源码已核实：`CAPBridgeViewController` 可子类化，
  `InstanceDescriptor(at:configuration:cordovaConfiguration:)` 公开，
  `registerPluginInstance` 无自动注册守卫，`native-bridge.js` 由
  `Bundle(for:)` 加载；8 个原生插件的类名与 JS 名已逐个按 npm 包核实
  （见 [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)）。
- [x] `manifest.json` 可解析；`GnoixPlugin-Info.plist` 为合法 XML；
  scheme XML 可解析；pbxproj 引用检查通过（11 个 Swift 文件各引用一次，
  无悬空 fileRef；`MoriWeb` 文件夹在 Resources phase；WebKit 在
  Frameworks phase）。
- [x] `swift build` / `swift test` 已在 CI 跑过：Build #67 core-linux
  51 秒全绿（2026-12-03）。
- [x] **iOS framework 已编译**：GitHub Actions Build #67（2026-12-03）
  全绿，产物 `MagicDD-4.7.0.gnoixplugin.zip` 已核实（manifest、arm64
  动态库、MoriWeb、native-bridge.js）。
- [ ] **真机验证进行中**：2026-12-03 首测加载失败（dlopen，缺
  `IONFilesystemLib.framework`）；本批次已把该库打进插件的
  `Frameworks/` 目录，待新包编出后重测：模块出现、Mori 界面正常、
  解析与下载可用。

在上述三项完成前，**不要把 4.7.0 当作已验证可用的发布**。
