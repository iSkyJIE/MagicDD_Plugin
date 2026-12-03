# MagicDD — 魔力

> Gnoix 插件：把 Mori 的爬虫引擎装进 Gnoix，解析 TikTok、YouTube、
> Instagram 等 18 个平台的媒体链接，下载到本地。
>
> A Gnoix plugin that brings the Mori scraper engine into Gnoix:
> resolve media links from 18 platforms — TikTok, YouTube, Instagram
> and more — and download them.

**状态 / Status：4.7.0，未在真机验证。** iOS 编译与 iPhone 真机验证尚未完成
（本仓库是在无 Xcode 的 Linux 环境上搭建的，见「验证状态」）。

---

## 目录 / Contents

- [它是什么 / What it is](#它是什么--what-it-is)
- [来源与许可 / Credit & license](#来源与许可--credit--license)
- [诚实说明 / Honest limits](#诚实说明--honest-limits)
- [安装 / Install](#安装--install)
- [构建 / Build](#构建--build)
- [语言跟随系统 / Language follows system](#语言跟随系统--language-follows-system)
- [宿主契约 / Host contract](#宿主契约--host-contract)
- [仓库结构 / Layout](#仓库结构--layout)
- [验证状态 / Verification status](#验证状态--verification-status)

---

## 它是什么 / What it is

Gnoix（https://github.com/iSkyJIE/Gnoix）的一个外部插件模块。粘贴媒体链接，
插件用 Mori 的爬虫引擎解析出可下载的媒体，播放走宿主的网页播放器，
下载保存到模块数据目录。

- 支持 18 个平台：TikTok、YouTube、Instagram、Twitter/X、Spotify、
  Bilibili、Pixiv、RedNote（小红书）、Douyin（抖音）、Threads、Pinterest、
  Apple Music、Facebook、Bandcamp、Reddit、TeraBox、SoundCloud、Weibo。
- 解析：标题 / 作者 / 缩略图 / 媒体类型（视频 / 图片 / 音频）/ 下载项列表
  （类型 + 画质标签）。
- 下载：按下载项给的直链 URL + 请求头（Referer 等）直接下载，保存到
  `Downloads`，文件名模板 `%(title)s-%(id)s.%(ext)s`，非法字符替换（见
  `Sources/MagicDDCore/FilenameSanitizer.swift`）。
- 历史记录：最近 20 条，存在宿主偏好设置里。
- 爬虫更新：设置页可检查上游 Mori 新版本，自动拉取新的 `bundle.js`
  （带缓存 + 回滚，失败时保留当前版本，见
  [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)）。

引擎映射与移植边界见 [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)。

## 来源与许可 / Credit & license

- 爬虫引擎来自 **[Mori](https://github.com/coflyn/Mori)**（coflyn，
  JavaScript + Capacitor 客户端媒体下载器，v4.7.0）。本插件**不是**
  Mori 本身：它把 Mori 的爬虫 `bundle.js`（原样内嵌）托管在
  JavaScriptCore 里，用 Swift 写桥接、界面与下载，砍掉了 Capacitor 壳、
  后台服务与 Android 专属功能。
- **许可：GPL-3.0-or-later**（见 [LICENSE](LICENSE)，与 Mori 相同，
  从上游原样复制）。Mori 是 GPL 授权，本插件作为衍生作品同样以
  GPL-3.0-or-later 发布。
- **品牌不同**：插件名是**魔力 / MagicDD**，不是 Mori；界面、图标与
  模块 id（`com.gnoix.plugin.magicdd`）均为独立品牌，不冒充上游。

## 诚实说明 / Honest limits

- **第三方下载站会坏**：YouTube 等平台走 Ytmp3.gg 之类的第三方下载站，
  不是官方接口。第三方站点一改版或一挂，解析就失败，只能等上游 Mori
  发新版 `bundle.js`，再用设置页的「检查爬虫更新」拉取；插件本身修不了。
- **`bundle.js` 是压缩过的黑盒**：上游源码不在仓库里（minified，
  约 91 KB）。插件只调用它暴露的 `__MoriCoreScrapers.scrape*` 函数，
  不改它的内部逻辑；它内部怎么解析、调了哪些站，插件看不见也控制不了。
- **不支持登录 / Cookie / 年龄限制绕过**；需要登录才能看的内容按爬虫
  返回的失败原样报错。
- **无 DRM**：受 DRM 保护的内容无法下载。
- **仅前台下载**：没有后台下载服务，离开插件或锁屏可能中断下载。
- **v1 没有工具箱**：Mori 的工具箱（格式转换、压缩等）不在 v1 范围，
  仅保留解析 / 下载 / 历史 / 设置；HTTP 类的轻量工具是后续候选。
- **不支持批量 / 队列、播放列表、频道、搜索**：v1 只支持单个链接。

## 安装 / Install

1. 用下面的构建步骤产出 `MagicDDPlugin-4.7.0.gnoixplugin.zip`，解压得到
   `MagicDDPlugin.gnoixplugin` 目录。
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

纯 Swift 核心 `MagicDDCore` 不依赖宿主、不依赖 SwiftUI，可直接跑测试：

```bash
bash scripts/build-core-linux.sh   # swift build + swift test
```

### 完整插件（需要 macOS + Xcode + Gnoix 仓库）

插件目标链接宿主提供的 `GnoixPluginKit`，**不自带宿主代码**：

```bash
# 1. 检出宿主，编译出 GnoixPluginKit.framework（宿主工程里是 target，没有独立 scheme）
git clone https://github.com/iSkyJIE/Gnoix ~/workspace/Gnoix
xcodebuild -project ~/workspace/Gnoix/Gnoix.xcodeproj -target GnoixPluginKit \
  -configuration Release -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO build

# 2. 把 GNOIX_PATH 指向包含 GnoixPluginKit.framework 的目录，打包插件
GNOIX_PATH=<含 GnoixPluginKit.framework 的目录> bash scripts/package-plugin.sh
# 产物：build/MagicDDPlugin.gnoixplugin/ 与 build/MagicDDPlugin-4.7.0.gnoixplugin.zip
```

构建产物**不签名**（`CODE_SIGNING_ALLOWED=NO`）；宿主加载外部插件时
会用宿主证书重签，这是宿主 `ModulePluginLoader` 的既有行为。

也可以用 GitHub Actions：`.github/workflows/build.yml` 在 macOS runner 上
检出 Gnoix、编译 PluginKit、打包插件并上传 artifact（保留 14 天）；
Linux job 只跑 `MagicDDCore` 测试。

> 注意：插件须与宿主用相同或兼容的 Swift 工具链编译（Swift 无稳定 ABI）。
> 若宿主升级 Xcode / Swift 版本后加载失败，先用同版本工具链重新打包。

## 语言跟随系统 / Language follows system

界面语言默认**跟随系统 / 宿主设置**，不写死中文：

- 宿主 `LanguageManager`（`AppLanguage`：system / zh-Hans / en，默认 system）
  是语言的唯一来源；插件用公开的 `LanguageManager.isCurrentlyEnglish()`
  判断当前语言，并监听 `.languageDidChange`
  （`GnoixLanguageDidChangeNotification`）即时刷新界面，无需重启。
- 文案在插件 framework 自带的 `Resources/zh-Hans.lproj/Localizable.strings`
  与 `Resources/en.lproj/Localizable.strings`，中文为基础语言。
  宿主只改写 `Bundle.main` 的语言，插件因此**显式读自己的 bundle**，
  不依赖 `Bundle.main.localizedString`。
- 所有界面字符串都走 `L.string(_:)`；中英文缺失时会回退到另一语言，
  再回退到 key 本身，界面不会出现空标签。

实现见 `Sources/MagicDDPlugin/Localization.swift`。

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
| 服务来源 | 只用注入的 `GnoixModuleContext`（preferences / theme / storage / network / logger），不用宿主单例，不 import 其他模块 |
| 播放 | `GnoixPlayerSurfaceRegistry.makeWebPlayer(url:)`（宿主提供的网页播放器） |
| iOS 要求 | iOS 16+ |

## 仓库结构 / Layout

```
MagicDD_Plugin/
├── manifest.json                  # 插件清单（id / apiVersion / entryClass / updateURL）
├── GnoixPlugin-Info.plist       # framework 内嵌清单模板（GnoixPlugin* 键）
├── Package.swift                  # 仅 MagicDDCore + 测试（Linux/macOS 可跑）
├── MagicDDPlugin.xcodeproj/       # 完整插件 framework 工程（需 Xcode + GnoixPluginKit）
├── Sources/
│   ├── MagicDDCore/               # 纯 Swift 核心，零宿主依赖
│   │   ├── Models.swift           # ScrapeResult / MediaItem / MoriPlatform / MoriError
│   │   ├── ScrapeParsing.swift    # 爬虫结果 envelope 解析（防御式）
│   │   ├── PlatformDetection.swift# URL → 18 平台判定
│   │   ├── FilenameSanitizer.swift# %(title)s-%(id)s.%(ext)s
│   │   └── BundleVersion.swift    # "4.7.0" 数值比较 / "v4.7.0" 前缀解析
│   └── MagicDDPlugin/             # 宿主插件层（import GnoixPluginKit + JavaScriptCore）
│       ├── MagicDDPluginEntry.swift # @objc 入口类
│       ├── MagicDDModule.swift      # GnoixModule 实现
│       ├── MagicDDHomeView.swift    # 粘贴 / 解析 / 结果卡片 / 下载 / 历史
│       ├── MagicDDSettingsView.swift# 文件名模板 / 超时 / 爬虫更新 / 关于
│       ├── Localization.swift       # 跟随系统语言
│       ├── MoriCore.swift           # JavaScriptCore 桥接（shim + bundle.js + 动态更新）
│       ├── MoriDownloader.swift     # URLSession 直接下载 + 进度
│       └── MoriHistory.swift        # 最近 20 条历史（preferences JSON）
├── Resources/
│   ├── bundle.js                  # Mori 爬虫 bundle（构建时由 scripts/fetch-bundle.sh 从上游 main 拉取并校验，不提交进仓库，见 docs/MORI-MAPPING.md）
│   ├── zh-Hans.lproj/Localizable.strings
│   └── en.lproj/Localizable.strings
├── Tests/
│   └── MagicDDCoreTests/          # XCTest（无网络）+ Fixtures/
├── scripts/
│   ├── build-core-linux.sh        # swift build + swift test
│   └── package-plugin.sh          # xcodebuild 打包 .gnoixplugin
├── .github/workflows/build.yml    # macOS 打包 + Linux 核心测试
└── docs/
    └── MORI-MAPPING.md            # Mori 引擎映射表（保留 / 砍掉 / 桥接设计 / 风险）
```

## 验证状态 / Verification status

- [x] 宿主契约已按 Gnoix 源码核实（2026-12-03）：apiVersion、manifest 字段、
  入口协议、模块协议、context 字段、播放器注册表、语言管理器。
  另核实：宿主工程有 `GnoixPluginKit` target，无独立 scheme，须按 target 编译。
- [x] Mori 引擎事实已按上游 clone 核实（2026-12-03）：`bundle.js`
  91,256 字节，sha256 见 [docs/MORI-MAPPING.md](docs/MORI-MAPPING.md)；
  18 个 `scrape*` 函数、结果 envelope、下载项结构、`__moriDeps` 依赖面。
- [x] `manifest.json` 可解析；`GnoixPlugin-Info.plist` 为合法 XML；
  scheme XML 可解析；pbxproj 引用检查通过（14 个 Swift 文件各引用一次，
  无悬空 fileRef；`bundle.js` 与 `Localizable.strings` 在 Resources phase；
  JavaScriptCore 在 Frameworks phase）。
- [ ] **`swift build` / `swift test` 未跑**：本机无 Swift 工具链。
  请在有 Swift 的机器上跑 `bash scripts/build-core-linux.sh`。
- [ ] **iOS framework 未编译**：本机无 Xcode。请在 macOS 上跑
  `bash scripts/package-plugin.sh`（或等 GitHub Actions 的 macOS job）。
- [ ] **未在真机验证**：需在 iPhone 上装 Gnoix，把打包好的
  `.gnoixplugin` 放进 Documents/Plugins，重启后确认模块出现、解析、
  播放、下载可用。

在上述三项完成前，**不要把 4.7.0 当作已验证可用的发布**。
