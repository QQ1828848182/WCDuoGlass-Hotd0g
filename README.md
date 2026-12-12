# WCDuoGlass 2.0 · hotd0g 版

在**非 iPhone Duo 的直板机**上，用数据层方式打开微信 8.0.81 的液态玻璃（Liquid Glass）界面。
**不注入 dylib、不重签微信、不越狱** —— 只改微信自己留在本地的实验缓存文件。

> [!CAUTION]
> 本项目依赖一个 iOS 沙盒逃逸漏洞，并会改写微信的私有数据文件。
> **使用本项目造成的任何后果（设备异常、微信数据损坏、账号风险等）由使用者自行承担。**
> 详见文末「风险与免责声明」。

---

## 2.0 改了什么

1.0.x 的沙盒层用的是 `forcequitOS/worse_query`（App Group 符号链接 + containermanagerd 查询）。
2.0 **完全移除 worse_query**，只用 **hotd0g**（`lostfnm/hotd0g`）：

| | 1.0.2 | 2.0（本版） |
|---|---|---|
| 沙盒逃逸 | worse_query：App Group 符号链接 → `container_query` → sandbox token | hotd0g：`siriactionsd` 的 `resolveBookmarkData:` 缺权限检查 + 伪造 `fp:` 书签 → PhotosFileProvider 相对穿越 / LocalStorage `fid=<inode>` |
| 系统上限 | iOS 26 / 27，27.3 beta 2 起被修补 | iOS 15.0 – 27.3 (RC) |
| 需要的签名能力 | **App Groups**（必需） | **com.apple.developer.siri**（部分证书必需），**不需要 App Group** |
| 载体 | 自己的 App Group 容器 | 设备上的 FileProvider 载体：iCloud Drive（`Mobile Documents` / `com~apple~CloudDocs`），或本 App 可访问的 `File Provider Storage` |
| 容器定位 | `container_query` 逐 class 试 | `LSApplicationProxy` 定位 + hotd0g 枚举 `Containers/Data/Application` 按容器身份匹配 + inode 反查兜底 |
| 可达范围 | App 数据容器、Shared AppGroup 等 | `/private/var/mobile/{Containers, Media, Library}`（mobile 拥有的内容；不含 Keychain、TCC、实时 Health） |

**实验缓存的写入/还原逻辑（PBCoder 编解码、插入、幂等覆盖、备份、回读校验、失败回滚）原样沿用 1.0.2**，
本次只替换「怎么拿到文件访问权」与「怎么定位微信容器」。

---

## 它做什么

微信 8.0.81 的液态玻璃由一个 AB 实验开关控制：

```objc
+[WCUIConfig isLiquidGlassRedesignEnabled]
  = [DeviceInfo isiPhoneDuo]  ||  [[WCLiquidGlassRedesignState sharedState] enabled]
                                  ↑ 直板机走这一支
```

`enabled` 在**每次冷启动进入主界面**时由 `-[CAppViewControllerManager openMainFrameFirstStep:]`
调用 `+[WCUIConfig updateLiquidGlassRedesignForAccountLogin:]` 读取，值来自实验 key
`clicfg_ios26_redesign_enabled`：

```objc
[[WCExpt externalIMP] getExpt:@"clicfg_ios26_redesign_enabled" withBoolDef:NO]
  → [ExptService getStringExpt:] → [ExptService getAppExpt:] → MMExptItem.exptArgs
```

这个 key 在未灰度的账号上**根本不在本地缓存里**，所以只改写已有值没用 —— 必须能插入新条目。
本工具往下面两个文件各插一条，让微信读到自己「被下发」了这个实验：

```
<微信 Data 容器>/Library/WechatPrivate/<MD5(用户名)>/mmexpt/
  exptappkey.cache    key -> exptId           ← 两个 map 都要写
  exptappitem.cache   exptId -> MMExptItem
```

`mmexpt` 的位置由 `+[CUtility GetLibraryCachePath]` 决定（名字带 Cache，实际是 `NSLibraryDirectory` + `/WechatPrivate`）。

---

## 沙盒层：只用 hotd0g

```
本 App
  └─ NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
       └─ -[VCVoiceShortcutManagerAccessWrapper resolveBookmarkData:completion:]
            （没有 VCAccessSpecifier 的 allowFileBookmarksAccess 检查）
            └─ 本 App 提供一份「真实」书签（载体），把其中 0x2070 记录
               整条换成 fp:/<真实 blob>/<provider>/<domain>/<item>
               → 解析 → FPSandboxingURLWrapper.scope → sandbox_extension_consume
```

三条路线，按顺序尝试（与 M7C10 的 `WQHotd0gBridge` 一致）：

1. **PhotosFileProvider 相对穿越** — `com.apple.mobileslideshow.PhotosFileProvider`，
   item 形如 `../../../../Data/Application/<UUID>/Library/WechatPrivate/...`。
   覆盖 `Containers`、`Media`，也尝试 `Library`。
2. **FileProvider.LocalStorage `fid=<inode>`** — 用 `fsgetpath` / `readdir` 的 `d_ino` 逐级拿到 inode，
   让 LocalStorage 把 inode 解析成路径。用于 `Library` 等 Photos 到不了的区域。
3. **普通书签解析** — 对目标路径自己生成书签再交给 siriactionsd 解析。

载体（真实 blob 来源）按以下顺序找：

1. `/private/var/mobile/Library/Mobile Documents`（iCloud Drive 已初始化时）；
2. `Mobile Documents/com~apple~CloudDocs` 及其子目录（深度 ≤ 2）；
3. 本 App 本来就有权限的目录：自己的 iCloud 容器、`Documents`、
   App Group 容器里的 `File Provider Storage`。

自动发现失败时，在「诊断」页点 **「选择载体文件（iCloud Drive）」**，用「文件」App
选一个 iCloud Drive 或「我的 iPhone」里的任意文件 —— 它的书签里就带着真实的 `fp:` 标识符。
选择会被存进 UserDefaults（`wcduoglass.carrierBookmark`），下次启动自动恢复。

> 设备上必须启用过 iCloud Drive / 文件 App，或至少存在一个 FileProvider 载体。
> 这是 hotd0g 链的硬性前提，工具没法凭空造出真实 blob。

书签字节改写（`0x2070` 记录替换 + TOC 重建 + 长度字段回填）与 `lostfnm/hotd0g` 的
`Hotd0gShim.m` 字节级一致，只是函数名换成了 `HD*`。

### 文件层：参考 M7C10

`iOSVNNews/M7C10` 的 `WQHotd0gBridge.m` 是把 hotd0g 用于「文件管理器」的成熟实现。
本工程沿用了它的这些做法：

- 多源载体发现 + 负缓存（避免每次都重新扫）；
- 三条路线的顺序与各自失败原因记录；
- `HDWalkInode`：从 `/private/var/mobile` 逐级用 `fid` 授权 + `readdir` 拿 `d_ino`；
- 容器定位：`Containers/Data/Application` 枚举 → `com.apple.containermanager.identity` xattr
  或 `.com.apple.mobile_container_manager.metadata.plist` 的 `MCMMetadataIdentifier` 匹配；
- 失败路径缓存、`ENOENT` 父目录预检查、授权集合上限。

没有引用的部分：M7C10 的 `worse_query` 回退、MobileHouseArrest、AirLift。

---

## 运行环境

| 项 | 要求 | 说明 |
|---|---|---|
| **iOS** | **15.0 – 27.3 (RC)** | hotd0g 的适用范围；27.3 正式版之后可能被修 |
| **微信** | **8.0.81** | key 名与判定链都是这个版本逆向出来的 |
| **设备** | 未越狱 iPhone（直板机） | 依赖侧载 |
| **签名** | **com.apple.developer.siri** | 默认 `WCDuoGlass.entitlements`（App Group + Siri）。证书不支持 App Groups 时用 `WCDuoGlass-siri-only.entitlements`；签名工具不接受 Siri 时退回 `WCDuoGlass-nosiri.entitlements`（可能 4097） |
| **载体** | iCloud Drive / 文件 App 已初始化 | 否则找不到 FileProvider blob，后端会报「没有可用的 FileProvider 载体」 |
| **账号** | 微信已登录过至少一次 | 否则没有 `mmexpt` 目录 |

### 构建依赖

- macOS + Xcode（Xcode 26.x 即可）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`project.yml` → `.xcodeproj`

```bash
brew install xcodegen
cd WCDuoGlass-2.0-Hotd0g
# 编辑 project.yml，把 DEVELOPMENT_TEAM 改成你自己的 Team ID
xcodegen generate
open WCDuoGlass.xcodeproj
```

### 预构建 IPA

仓库**不发布 Release**，IPA 只在 GitHub Actions 的构建产物里：

1. 打开 [Actions](https://github.com/QQ1828848182/WCDuoGlass-Hotd0g/actions) → 最近一次 `build`；
2. 页面底部 **Artifacts** → 下载 `WCDuoGlass-unsigned-<run号>`，解压得到 `WCDuoGlass-unsigned.ipa`；
3. 用 Esign / Feather / SideStore 等自行签名安装。

命令行构建（无签名，交给侧载工具重签）：

```bash
xcodebuild -project WCDuoGlass.xcodeproj -scheme WCDuoGlass \
  -sdk iphoneos -configuration Debug \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

带 Siri entitlement 签名（自签 / Esign / Feather / 有 `com.apple.developer.siri` 的证书）时，
用 `WCDuoGlass.entitlements`；只有普通开发证书或免费证书时，把 `project.yml` 里的
`CODE_SIGN_ENTITLEMENTS` 改成 `WCDuoGlass-nosiri.entitlements`，或让侧载工具直接替换。

---

## 使用步骤

1. **完全退出微信**（上滑清掉后台）。
2. 「诊断」页 →「检测后端能力」：
   - 看 `com.apple.developer.siri`、XPC 连接、载体来源、三条路线实测结果；
   - 正常应看到 `授权实测` 里 `Containers` / `Media` 打勾。
3. 「诊断」页 →「定位实验目录」，应能看到 `mmexpt`。
4. 「开关」页 → 打开开关。**开 = 写入并设为 1，关 = 还原到修改前的状态**。
5. **冷启动微信**。

### 开关行为（与 1.0.2 相同）

- **开**：key 不存在就插入；已存在就覆盖它的 item。反复开关不会堆积重复条目。
- **关**：还原到第一次修改前的状态（原本不存在 → 从两个 map 删掉；原本存在 → 恢复原始 item 字节）。
  原始状态记录在 UserDefaults（`wcduoglass.toggle.<dir>.<key>`）。
- **多账号要分别操作**：每个账号一份独立的 `mmexpt` 缓存。

### 诊断工具

- **后端诊断**（新增）：环境 / entitlement / XPC / 载体 / 三条路线实测 / 最近日志。
- **字节级诊断（hexdump）**：完整 hexdump + 逐偏移试解析，写入被拒时自动触发。
- **写入验证**：把我们的 item 与文件中真实下发的条目逐字段对比，并按微信的判定条件核对。
- **扫描**：只读，列出目标 key 在哪些缓存文件里出现。

### 排错

| 现象 | 原因 / 处理 |
|---|---|
| XPC `NSCocoaErrorDomain 4097` | 先看诊断里的 `签名权限快照`（`siri` / `dev` / `appid` / `groups`）|

### 签名：4097 的判定表

App 内诊断会打印一行 `签名权限快照`，对照下表：

| 快照 | 含义 | 处理 |
|---|---|---|
| `siri=1 dev=1` | Xcode 开发签名 | 正常应能连上；若仍 4097，看 `appid` 是否是 `TEAMID.com.example.wcduoglass`（不是则签名时 bundle id 被改写） |
| `siri=1 profile_siri=0` | 签名器把 Siri 写进了二进制，但 `.mobileprovision` 没有这条 | **这是共享签名服务最常见的情况**：系统不采信，XPC 在 resume 时被内核中断（4097）。必须换 profile |
| `siri=1 profile_siri=1 dev=0` | profile 与二进制都有 Siri，但不是开发签名 | iOS 27 上这类 entitlement 常只在开发签名下完全放行 → 用 Xcode / 自己的开发 profile |
| `profile_siri=1` 但 `match=0` | profile 的 App ID 与 bundle id 不一致（签名服务常见） | 用你自己的 App ID 重签，或让签名器把 bundle id 改成 profile 的 App ID；否则系统级服务会按 App ID 核对调用方并中断连接 |
| `siri=1 dev=0 groups=(空)` | 自签证书但没带 App Group | 签名时带上 `com.apple.security.application-groups` |
| `siri=0` | entitlement 被签名工具剥掉了 | 换证书 / 换签名器，或先用 `WCDuoGlass-2.0.2-Hotd0g-unsigned.ipa` 让签名器自己填 |

自查 `.mobileprovision`：

```bash
security cms -D -i your.mobileprovision | grep -A2 "com.apple.developer.siri"
# 应输出 <key>com.apple.developer.siri</key><true/>
```

`WCDuoGlass-signed.entitlements` 是给签名器用的示例：把 `TEAMID` 换成你的 Team ID、bundle id 改成 profiles 里的 App ID 即可。
| 「没有可用的 FileProvider 载体」 | 设备没启用 iCloud Drive / 文件 App；先在「文件」App 里打开 iCloud 云盘，或登录 iCloud |
| 容器找不到 | 微信没装 / 没登录过；或 hotd0g 授权被拒（看诊断里 `Containers/Data/Application` 是否打勾） |
| 定位到 mmexpt 但读写失败 | 目录扩展没覆盖到子文件；把诊断日志发出来看三条路线各自的 errno |
| 写入成功但微信没变化 | 微信没完全退出（内存表写回覆盖了磁盘），或服务端同步覆盖；重新开关一次 |
| 升级微信后失效 | key 名 / 目录 / PBCoder 格式都是 8.0.81 的；先跑「扫描」和「字节级诊断」 |

---

## 已知限制

- **服务端同步可能覆盖**。`checkToGetSvrAppExpt` 每次 `getAppExpt:` 都会向服务器拉列表；
  常规同步不会抹掉插入的条目，但**只要微信在运行，内存表写回就可能覆盖磁盘**。
- **退出登录会强制关闭**（`closeMainFrameWithoutReset` 以 `arg = 0` 调用同一方法）。
- **`isLargeNavigationItem` 改不了**，它是派生值，液态玻璃打开后自动变 `NO`。
- **微信版本升级后大概率失效**。
- **液态玻璃是全局 UI 改动**，官方仍在灰度，UI 瑕疵属正常。
- hotd0g 不含 **Keychain、TCC、实时 Health**，所以本工具只能碰微信的文件数据。

---

## 风险与免责声明

1. **依赖 iOS 沙盒漏洞。** hotd0g 利用 `siriactionsd` 缺失的权限检查与 `PhotosFileProvider`
   的路径穿越，属于**绕过系统安全机制**。Apple 已在 27.3 RC 之后陆续修补。
2. **会改写微信的私有数据文件。** 工具有结构校验、自动备份、回读校验与失败回滚，
   但任何写入第三方 App 私有数据的操作都有风险。
3. **只在原作者单一设备上验证过 1.0.x 的逻辑**；2.0 的 hotd0g 后端在本机（Linux）只做了
   静态检查，**尚未在真机验证**。请先在备份过的设备上试。
4. **没有代码签名保证。** 默认 ad-hoc 打包，需要自己用侧载工具重签；App Group 可能被改名。
5. **可能随时失效。**
6. **开源许可传染。** 引用了 GPL-3.0 的 hotd0g 与 M7C10，本工程整体按 **GPL-3.0** 授权。

> 本项目仅用于**技术研究与学习**，请勿用于任何非法用途。

---

## 基于哪些开源项目

| 项目 | 用途 | 许可 |
|---|---|---|
| [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) | 沙盒逃逸原理 + 书签序列化（`Hotd0gShim.m`） | **GPL-3.0**，© 2026 Simon Münch |
| [iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10) | 文件访问层：载体发现、三条路线、inode walk、容器身份识别（`WQHotd0gBridge.m`） | **GPL-3.0-or-later** |
| [PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass) | 工程骨架、PBCoder 编解码、实验缓存写入/还原/诊断 | **GPL-3.0** |
| [forcequitOS/worse_query](https://github.com/forcequitOS/worse_query) | 1.0.x 的沙盒层，2.0 已移除 | GPL-3.0 |

> `Sources/WCHotd0g.{h,m}` 改编自 hotd0g 与 M7C10，保留原始版权声明；
> `Sources/WCSandbox.{h,m}` 为适配 hotd0g 重写的门面层；其余文件沿用 WCDuoGlass 1.0.2。

## 目录结构

```
WCDuoGlass-2.0-Hotd0g/
├── project.yml                     XcodeGen 配置
├── WCDuoGlass.entitlements         默认：App Group + com.apple.developer.siri
├── WCDuoGlass-siri-only.entitlements 备用：仅 Siri（证书无 App Groups）
├── WCDuoGlass-nosiri.entitlements  备用：仅 App Group（证书无 Siri）
├── Sources/
│   ├── WCHotd0g.{h,m}              hotd0g 后端（XPC / 书签 / 三条路线 / 诊断）
│   ├── WCSandbox.{h,m}             门面：授权、微信容器定位、mmexpt 发现
│   ├── PBWire.{h,m}                protobuf 线格式解析与重编码
│   ├── ExptStore.{h,m}             扫描、改写、备份、还原、校验
│   ├── ExptInsert.{h,m}            插入 / 幂等写入 / 还原 / hexdump / 验证
│   ├── AppModel.swift              状态与业务逻辑
│   ├── ContentView.swift           UI
│   ├── App.swift
│   └── Bridge.h                    ObjC 桥接头
└── docs/
    ├── ARCHITECTURE-HOTD0G.md      2.0 的调用链与代码地图
    ├── TESTING.md                  真机验证清单（含每一步的期望日志）
    └── MEMORY-2026-12-05.md        1.0.x 时期的结论速查（历史保留）
```

## 许可

本工程整体按 **GPL-3.0** 授权。见 [LICENSE](LICENSE)。