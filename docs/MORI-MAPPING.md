# Mori → MagicDD 映射 / Mori → MagicDD Mapping

Mori 上游：**coflyn/Mori**（https://github.com/coflyn/Mori），
**v4.7.0**，GPL-3.0-or-later，JavaScript + Capacitor 客户端媒体下载器。
本插件**不是** Mori 的移植版本：它把 Mori 的爬虫 `bundle.js` 原样内嵌，
用 JavaScriptCore 托管，Swift 只写桥接、界面与下载；Capacitor 壳、
后台服务与 Android 专属功能全部砍掉。下表说明每一项的对应关系、
移植程度与诚实边界。

Upstream Mori: **coflyn/Mori**, **v4.7.0**, GPL-3.0-or-later, a
JavaScript + Capacitor client-side media downloader. This plugin is **not**
a port of Mori: it embeds Mori's scraper `bundle.js` verbatim, hosts it in
JavaScriptCore, and implements only the bridge, UI and downloading in Swift;
the Capacitor shell, background services and Android-only features are cut.

## 内嵌 bundle / Embedded bundle

| 项 | 值 |
|---|---|
| 文件 | `Resources/bundle.js`（构建时由 `scripts/fetch-bundle.sh` 从上游 `main` 分支拉取的 `public/js/scrapers/bundle.js`，一个字节未改；不提交进仓库，见下） |
| 大小 | 91,256 字节（2026-12-03 的 main） |
| sha256 | `bc8d1ce25f19bc94baad9fb2cab9d1687af558344d2322e3e7ec3b0a31169b89`（2026-12-03 克隆的 main；main 每天都在变，构建时以拉取到的版本为准，校验方法是文件非空且包含 `__MoriCoreScrapers`，sha256 打印在构建日志里） |
| Mori 版本 | 4.7.0（上游 `package.json` version 字段核实；v4.7.0 release 是 2026-11-28 发布的，比 main 旧，故构建用 main 而不用 tag） |
| 导出 | `window.__MoriCoreScrapers`（IIFE），18 个 `scrape*` + 5 个 `set*Source` + `scraperFetch` + `createScraperResult` |
| 校验方法 | `scripts/fetch-bundle.sh` 在 CI 打包前拉取并校验（非空 + 含 `__MoriCoreScrapers`，不符则拒绝构建）；打包脚本 `scripts/package-plugin.sh` 还会在打包后校验 framework 内的 `bundle.js` 非空且包含 `__MoriCoreScrapers`，缺失则失败 |

## 保留 / Kept

| Mori 能力 | Mori 位置 | 本插件实现 |
|---|---|---|
| 18 平台爬虫：TikTok、YouTube、Instagram、Twitter/X、Spotify、Bilibili、Pixiv、RedNote、Douyin、Threads、Pinterest、Apple Music、Facebook、Bandcamp、Reddit、TeraBox、SoundCloud、Weibo | `public/js/scrapers/bundle.js`（`__MoriCoreScrapers.scrape*`） | `Sources/MagicDDPlugin/MoriCore.swift` — JavaScriptCore 托管 bundle.js，`resolve(url:)` 按平台调对应的 `scrapeX(url)`；平台判定在 `Sources/MagicDDCore/PlatformDetection.swift` |
| 爬虫结果 envelope：成功 `{status: true, result}` / 失败 `{status: false, message, statusCode?}` | `createScraperResult(ok, payload, statusCode?)` | `Sources/MagicDDCore/ScrapeParsing.swift` — 防御式解析：缺字段给默认值，`downloads` 按 URL 去重，保留 `headers` |
| 结果结构 `{title, author, thumbnail, type, downloads, sourceUrl}` | 同上 | `Sources/MagicDDCore/Models.swift` — `ScrapeResult` / `MediaItem` |
| 下载项 `{type, quality?, url, thumbnail?, headers?, isMirror?}`，`url` 为直链媒体 URL，`headers`（常为 Referer/Cookie）必须随下载请求发送 | 同上 | `Sources/MagicDDPlugin/MoriDownloader.swift` — URLSession 下载，带 `headers`，保存到 `context.storage.dataDirectory/Downloads`，进度回调 |
| 文件名模板 `%(title)s-%(id)s` + 非法字符清理 | Mori 设置 / 文件命名逻辑 | `Sources/MagicDDCore/FilenameSanitizer.swift`；模板可在设置页改 |
| 历史记录 | Mori 历史页 | `Sources/MagicDDPlugin/MoriHistory.swift` — 最近 20 条，preferences JSON |
| 请求超时设置（`mori_request_timeout`，5–180 秒，默认 30 秒） | bundle 读 `localStorage` | 设置页 stepper，localStorage shim 以 `context.preferences` 为后端 |
| 爬虫动态更新 | Mori 的版本检查概念 | `MoriCore.checkForBundleUpdate()`（见下「动态更新设计」） |
| 语言跟随系统 | Mori 多语言 | `Sources/MagicDDPlugin/Localization.swift`，zh-Hans + en，key 集完全一致 |

## 砍掉 / Cut

| Mori 能力 | 状态 | 原因 / 替代 |
|---|---|---|
| Capacitor 壳（App、路由、原生插件层） | 砍掉 | 插件跑在 Gnoix 宿主进程内，不需要也不可能再套一个 Capacitor 壳；UI 用 SwiftUI 重写 |
| 后台下载服务 / 后台任务 | 砍掉 | iOS 后台能力受宿主控制；v1 仅前台下载 |
| 工具箱（格式转换、压缩、PDF、嗅探等） | v1 不含 | 超出 v1 范围；HTTP 类的轻量工具是 phase-2 候选，见 README「诚实说明」 |
| 批量 / 队列下载 | v1 不含 | phase-2 候选 |
| 内置播放器 | 砍掉 | 播放走宿主 `GnoixPlayerSurfaceRegistry.makeWebPlayer(url:)` |
| 登录 / Cookie 管理 / 账号 | 砍掉 | 无登录、无 Cookie 持久化；需登录的内容按爬虫失败原样报错 |
| Android 专属功能（APK 更新、分享、气泡、锁屏等） | 砍掉 | 与 iOS 插件无关 |
| 推送 / 通知 | 砍掉 | 插件不发通知 |

## 桥接设计 / Bridge design

`MoriCore`（`Sources/MagicDDPlugin/MoriCore.swift`）在 JavaScriptCore 里
按以下顺序建引擎，缺一步都会导致爬虫不可用：

1. 创建 `JSContext`；`window` = 全局对象。
2. `console` shim：`log` / `warn` / `error` → `context.logger`。
3. `localStorage` shim：以后端 `context.preferences` 的字符串值为准；
   bundle 读的键：`mori_request_timeout`（默认 30 秒）、
   `mori_header_spoofing`（默认 true，除非值为 `"false"`）、
   `mori_bypass_ssl`、`mori_force_ipv4`、`mori_doh`（默认 `"off"`）。
4. `MoriMainBridge`：`httpRequestAsync(jsonString, callbackId)` 与
   `httpRequest(jsonString)`，走 URLSession；超时取
   `mori_request_timeout`；完成时回调
   `window.__moriNativeCallbacks[callbackId](jsonString)`，成功
   `{status, headers, data, url}`（`data` 为 UTF-8 字符串正文），
   网络失败 `{status: 0, error}`，且**恰好回调一次**。
   `responseType: "arraybuffer"` 也按字符串回传——需要字节的场景
   用的都是直链媒体 URL，不走 scraperFetch。
5. `fetch` shim：同一 URLSession 路径，JS 侧用 Promise executor
   回调 Swift block 来 resolve / reject。
6. `__moriDeps` stub 脚本（见下节）。
7. 执行 bundle.js 文本（内嵌版，否则缓存的更新版，若有效）。
8. 校验 `__MoriCoreScrapers` 存在，否则引擎未就绪（`MoriError.engineNotReady`）。

调用约定：每个 scrape 函数只接受**一个参数**（URL 字符串），返回
Promise。Swift 侧用 `JSValue.invokeMethod("then", …)` 挂 Swift block，
以 checked continuation 恢复；`resolve(url:)` 流程为：平台判定 →
调 `scrapeX(url)` → 等 Promise → 解析 envelope → 失败时抛
`MoriError.scrapeFailed（爬虫自己的 message）`、无媒体时抛
`.noMedia`、不支持的平台抛 `.unsupportedPlatform`。

**线程规则**：`JSContext` 不是线程安全的。所有 JS 调用必须经过一个
专用串行队列 / actor，`MoriCore` 内所有 scrape 调用都汇到这一个队列，
不得从任意线程直接碰 `JSContext`。

**请求头规则**：桥必须原样发送 scraperFetch 算出的请求头（它已加好
UA / Referer / Accept 等）；缺失时才可补默认值（如 `Accept: */*`），
不得擅自加头。

### `__moriDeps` stub 面 / `__moriDeps` stub surface

bundle.js 执行前必须存在 `window.__moriDeps = {utils, urlUtils, core}`。
核实到的使用面（minified 变量名已还原）：

| 字段 | bundle 内的用法 | stub 实现 |
|---|---|---|
| `utils.getUserAgent()` | 取 UA | 返回桌面 Chrome UA 字符串（取 bundle 内的 `CHROME_UA` 常量值） |
| `utils.CapacitorHttp` | 仅当无 MoriMainBridge 时的回退请求路径 | 提供 stub 对象，`request(options)` 经 Swift 桥做 fetch 等价调用，返回 `{status, headers, data, url}`；本插件桥恒存在，所以只是安全网 |
| `utils.CHROME_UA` / `CHROME_DESKTOP_UA` / `SAFARI_MOBILE_UA` | 常量 | 直接取 bundle 内的字符串常量值 |
| `utils.decodeSnapSave(s)` | 解码 | 按上游 `public/js/utils/http.js` 或 `media.js` 的定义忠实重实现 |
| `utils.serializeData(obj)` | 序列化 | 生成 URL 编码的 `k=v&…` 字符串 |
| `utils.getCookiesFromHeaders(headers)` | 解析 `set-cookie` | 按上游 `public/js/utils/http.js` 的确切形状实现，返回 `Cookie: a=b; c=d` 形式的字符串 |
| `utils.extractFinalUrl(...)` / `utils.cleanUrl(url)` | URL 清理 | 按上游定义忠实重实现 |
| `urlUtils.getCleanUrl(text)` | **每个** scraper 都用：去 tracker 参数、shorts → `watch?v=`、bilibili 保留 `p=`、terabox 保留 `surl` | 按 `public/js/utils/urlUtils.js` + 依赖 `public/js/utils/shareLink.js`（`firstHttpUrl`、`parseShareText`）的逻辑实现；这两个文件无浏览器 API（urlUtils.js 只用 `URL` / `URLSearchParams`；shareLink.js 须先核实同样无 document / localStorage 引用，若有则只重实现那两个函数） |
| `core` | 只 import 一次，从不使用（零属性访问） | stub 为 `{}` |
| `utils/index.js` | 只是 re-export（plugins.js / http.js / device.js / toast.js / sound.js / media.js） | **不要加载**这些文件；只提供上面列出的 stub 函数 |

bundle **不用** `document` / `navigator`；`XMLHttpRequest` 只作为请求头
字符串值出现，从不构造；`fetch(` 只出现在回退路径（我们的桥恒存在）。
`localStorage` 只读上面列出的 5 个键。

### YouTube 说明

YouTube 走 Ytmp3.gg 等**第三方下载站**，不是 Innertube——旧 YT-DLP
插件的 Innertube 403 问题在这里不适用。代价是第三方站点的稳定性
直接决定 YouTube 解析的可用性（见「已知风险」）。

## 动态更新设计 / Dynamic update design

`MoriCore.checkForBundleUpdate() -> BundleUpdateStatus`
（`.upToDate` / `.updated(String)` / `.failed(String)`）：

1. GET `https://api.github.com/repos/coflyn/Mori/releases/latest`（**不**
   用用户 GitHub 凭证；未认证 GitHub API 限流 60 次/小时，足够用），
   读 `tag_name`（如 `v4.7.0` → `4.7.0`，`BundleVersion` 负责去 `v` 前缀）。
2. 按组件数值比较新旧版本；不新则 `.upToDate`。
3. 较新则下载 `https://raw.githubusercontent.com/coflyn/Mori/main/public/js/scrapers/bundle.js`。
4. 校验：非空 **且** 包含 `__MoriCoreScrapers`，否则视为失败。
5. 通过则保存到缓存目录（`context.storage` 的 cache 目录，文件
   `bundle.js`；旧版保留为 `bundle.js.prev` 供回滚），用新 bundle
   重建 JSContext，持久化版本号 + 上次检查日期到 preferences。
6. **任何**失败：保留当前 bundle，返回 `.failed(reason)`，绝不崩溃。
7. 首次 `resolve` 若从未检查过，fire-and-forget 触发一次检查，
   **不阻塞**本次解析。

## 已知风险 / Known risks

| 风险 | 说明 |
|---|---|
| 第三方下载站改版 / 挂掉 | YouTube 等平台依赖 Ytmp3.gg 之类站点；一改版解析就失败，直到上游发新 bundle.js 并由用户在设置页拉取。插件修不了，只能诚实报错。 |
| 上游 bundle.js 是压缩黑盒 | 内部逻辑不可审计；上游可能在不通知的情况下改行为。缓解：动态更新前校验 `__MoriCoreScrapers` 存在，失败回滚到 `bundle.js.prev`。 |
| 未认证 GitHub API 限流 | 更新检查走未认证 API（60 次/小时）；检查频率低，不构成问题，但不要高频轮询。 |
| 爬虫返回字段缺失 | 上游结果字段可能缺失/为空；解析层已按防御式写（缺字段给默认值），但仍可能出现标题为空等情况，UI 需容忍。 |
| `headers` 丢失会下载失败 | 部分下载项要求带 Referer/Cookie；`MoriDownloader` 必须原样带上 `headers`，丢了就会 403。 |
| JSContext 线程安全 | 违反串行队列规则会在真机上随机崩溃；这是实现时最容易踩的坑。 |
| 第三方站点的内容合规 | 爬虫调的是第三方站；下载受版权保护的内容由用户自行负责，插件不做 DRM 与版权判断。 |
