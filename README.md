# WCDuoGlass 2.1 · LiveContainer 版

在**非 iPhone Duo 的直板机**上，用数据层方式打开微信 8.0.81 的液态玻璃（Liquid Glass）界面。
**不注入 dylib、不重签微信、不越狱** —— 只改微信自己留在本地的实验缓存文件。

> [!CAUTION]
> 本项目依赖一个 iOS 沙盒逃逸漏洞，并会改写微信的私有数据文件。
> **使用本项目造成的任何后果（设备异常、微信数据损坏、账号风险等）由使用者自行承担。**

---

## 运行方式：必须放在 LiveContainer 里

**把 IPA 导入 LiveContainer，从 LC 里启动。** 不做这一步，普通签名安装会卡在 VoiceShortcuts XPC（`interrupted` / 4097）。

原因很简单：

- hotd0g 要连 `com.apple.siri.VoiceShortcuts.xpc`。iOS 27 会按调用方的**签名身份/沙盒**核对，普通侧载签名（尤其共享证书，App ID 被换成签名服务的）会在 `resume` 时被内核中断；
- LiveContainer 把 Guest App 跑在**自己的进程**里，进程继承 LC 本体的开发签名（`get-task-allow=1`）与容器，XPC 直接可用；
- LC 的共享容器还让 App 的 `Documents` 落在 Files 的 FileProvider 域里，hotd0g 需要的「真实 `fp:` 载体」可以**自动拿到**，不需要选文件、不需要 iCloud Drive。

所以 2.1 起：

| | 2.0.x | 2.1 |
|---|---|---|
| 运行方式 | 普通安装 + 证书签名 | **LiveContainer 容器内运行** |
| Guest App 签名 | 依赖证书与 entitlement | **不需要**（LC 本体自己签） |
| 载体 | 自动发现 | **自动**（本 App 的 `Documents/载体.txt`） |
| entitlements | 有 | 无 |

LC 本体必须是你自己用**开发证书**签的（AltStore / SideStore / Xcode 都行，带 `get-task-allow`）。

---

## 它做什么

微信 8.0.81 的液态玻璃由一个 AB 实验开关控制：

```objc
+[WCUIConfig isLiquidGlassRedesignEnabled]
  = [DeviceInfo isiPhoneDuo]  ||  [[WCLiquidGlassRedesignState sharedState] enabled]
```

`enabled` 在**每次冷启动进入主界面**时由 `-[CAppViewControllerManager openMainFrameFirstStep:]`
调用 `+[WCUIConfig updateLiquidGlassRedesignForAccountLogin:]` 读取，值来自实验 key
`clicfg_ios26_redesign_enabled`。

这个 key 在未灰度的账号上**根本不在本地缓存里**，所以要能**插入**新条目：

```
<微信 Data 容器>/Library/WechatPrivate/<MD5(用户名)>/mmexpt/
  exptappkey.cache    key -> exptId
  exptappitem.cache   exptId -> MMExptItem
```

工具会往这两个文件各插一条，让微信读到自己「被下发」了这个实验；关开关时还原到第一次修改前。

---

## 沙盒层（hotd0g）

```
NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
  └─ -[VCVoiceShortcutManagerAccessWrapper resolveBookmarkData:completion:]
       └─ 把载体书签里的 0x2070 记录换成伪造的 fp: 标识符
          → PhotosFileProvider 相对穿越 / LocalStorage fid=<inode>
          → sandbox_extension_consume
```

载体（真实 `fp:` 来源）按顺序自动尝试：

1. 本 App 的 `Documents/载体.txt`（LC 容器里就是 FileProvider 域）；
2. `/private/var/mobile/Library/Mobile Documents`、`com~apple~CloudDocs`；
3. 本 App 的 iCloud 容器、App Group 里的 `File Provider Storage`。

三条授权路线依次尝试：Photos 穿越 → LocalStorage `fid=<inode>` → 普通书签；每条都用 `opendir/open` 实测。

文件访问层（载体发现、inode walk、容器身份识别）参考 `iOSVNNews/M7C10` 的 `WQHotd0gBridge`。

---

## 前置条件

| 项 | 要求 |
|---|---|
| **运行环境** | **LiveContainer**（LC 本体由你自己的开发证书签名） |
| **iOS** | 15.0 – 27.3 (RC) |
| **微信** | 8.0.81，且已登录过至少一次 |
| **设备** | 未越狱 iPhone（直板机） |

---

## 安装

1. 用你自己的开发证书签好 LiveContainer；
2. 把 `WCDuoGlass-2.1.x-unsigned.ipa` 导入 LiveContainer（LC 的「导入 IPA」）；
3. 从 LC 里启动 WCDuoGlass。

不再需要给这个 App 单独签名，也不需要 Siri / App Group / 描述文件。

从 Actions 取最新 IPA：仓库 → **Actions** → 最近一次 `build` → 页面底部 **Artifacts**（`WCDuoGlass-unsigned-<run号>`）。仓库不发布 Release。

---

## 使用步骤

1. **完全退出微信**（上滑清掉后台）。
2. 「诊断」→「检测后端能力」。期望：

   ```
   运行环境：LiveContainer 容器
   get-task-allow：1
   连接：成功
   载体：…/Documents/载体.txt → fp 标识符 N 字节
   /private/var/mobile/Containers        ✅
   /private/var/mobile/Media             ✅
   ```

3. 「诊断」→「定位实验目录」，应直接命中
   `…/Library/WechatPrivate/<MD5>/mmexpt`。
4. 「开关」→ 打开（写入并置 1）。
5. **冷启动微信**。

### 开关行为

- **开**：key 不存在就插入；已存在就覆盖 item；反复开关不堆重复条目。
- **关**：还原到第一次修改前（原本不存在 → 从两个 map 删掉；原本存在 → 恢复原始 item 字节）。
- **多账号分别操作**：每个账号一份 `mmexpt`。

### 诊断工具

- 后端诊断：运行环境 / 环境快照 / XPC / 载体 / 三条路线实测 / 最近日志。
- 字节级诊断（hexdump）：写入被拒时自动触发。
- 写入验证：与真实条目逐字段对比，按微信判定条件核对。
- 备份：改写前自动备份到 App 的 `Documents/Backups`。

### 排错

| 现象 | 处理 |
|---|---|
| `运行环境：普通安装` | 没在 LC 里跑；从 LiveContainer 启动本 App |
| `连接：失败 … 4097 / interrupted` | 确认 LC 本体是开发签名（`get-task-allow=1`），杀掉 App 重开 |
| `没有可用的 FileProvider 载体` | 确认是从 LC 启动（LC 的 Documents 才对 Files 暴露）；检查 `Documents/载体.txt` 是否存在 |
| 容器找不到 | 微信未安装/未登录；看诊断里 `Containers/Data/Application` 是否 ✅ |
| 定位到 mmexpt 但读写失败 | 看三条路线的 errno，发日志 |
| 写入成功但微信没变化 | 微信没完全退出（内存表写回覆盖），或服务端同步覆盖；重新开关一次 |

---

## 已知限制

- 服务端同步可能覆盖；微信运行中会写回内存表。
- 退出登录会强制关闭开关。
- 微信版本升级后 key/目录/PBCoder 结构可能变化。
- 液态玻璃是全局 UI 改动，官方仍在灰度，瑕疵正常。
- hotd0g 不含 Keychain、TCC、实时 Health。

---

## 风险与免责声明

1. 依赖 iOS 沙盒漏洞（siriactionsd 缺失的权限检查 + PhotosFileProvider 路径穿越），属于绕过系统安全机制。
2. 会改写微信私有数据文件；工具有结构校验、备份、回读校验与回滚，但仍有风险。
3. 只在少量设备上验证过，未覆盖所有 iOS/微信组合。
4. 可能随时失效。
5. 引用 GPL-3.0 的 hotd0g 与 M7C10，本工程整体按 **GPL-3.0** 授权。

> 仅用于技术研究与学习。

---

## 基于哪些开源项目

| 项目 | 用途 | 许可 |
|---|---|---|
| [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) | 漏洞原理 + 书签序列化 | GPL-3.0，© 2026 Simon Münch |
| [iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10) | 文件访问层：载体发现、三条路线、inode walk、容器身份 | GPL-3.0-or-later |
| [PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass) | 工程骨架、PBCoder 编解码、缓存写入/还原 | GPL-3.0 |

## 目录结构

```
WCDuoGlass-2.1/
├── project.yml                 XcodeGen 配置（无 entitlements）
├── Info.plist                  UIFileSharingEnabled / LSSupportsOpeningDocumentsInPlace
├── Sources/
│   ├── WCHotd0g.{h,m}          hotd0g 后端（XPC / 书签 / 三条路线 / 自动载体 / 诊断）
│   ├── WCSandbox.{h,m}         门面：授权、微信容器定位、mmexpt 发现
│   ├── PBWire.{h,m}            protobuf 线格式解析与重编码
│   ├── ExptStore.{h,m}         扫描、改写、备份、还原、校验
│   ├── ExptInsert.{h,m}        插入 / 幂等写入 / 还原 / hexdump / 验证
│   ├── AppModel.swift          状态与业务逻辑
│   ├── ContentView.swift       UI
│   ├── App.swift
│   └── Bridge.h
├── docs/
│   ├── ARCHITECTURE-HOTD0G.md
│   └── TESTING.md
└── tools/audit.py
```

## 许可

GPL-3.0。见 [LICENSE](LICENSE)。