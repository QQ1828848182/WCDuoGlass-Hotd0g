# WCDuoGlass 2.1

在**非 iPhone Duo 的直板机**上，用数据层方式打开微信 8.0.81 的液态玻璃（Liquid Glass）界面。
不注入 dylib、不重签微信、不越狱——只改微信自己留在本地的实验缓存文件。

> **风险自负。** 本项目依赖 iOS 沙盒逃逸漏洞，并会改写微信的私有数据文件。
> 设备异常、微信数据损坏、账号风险等后果由使用者承担。仅用于技术研究。

---

## 必须运行在 LiveContainer 里

把 `WCDuoGlass-2.1.0-LC-unsigned.ipa` 导入 **LiveContainer**，从 LC 里启动。普通安装会卡在
VoiceShortcuts XPC（`interrupted` / 4097）。

原因：

1. hotd0g 要连 `com.apple.siri.VoiceShortcuts.xpc`。iOS 27 按调用方的签名身份核对，普通侧载签名
   （尤其共享证书把 App ID 换成了签名服务的）会在 `resume` 时被内核掐断；
2. LiveContainer 把 Guest App 跑在自己的进程里，继承 LC 本体的开发签名（`get-task-allow=1`），
   XPC 直接可用；
3. LC 的共享容器让 App 的 `Documents` 落在 Files 的 FileProvider 域里，hotd0g 需要的真实 `fp:` 
   载体可以自动拿到。

所以这个 App **不需要单独签名、不需要证书能力、不需要描述文件**。LC 本体必须是你自己用开发证书
签的（AltStore / SideStore / Xcode 均可）。

| 项 | 要求 |
|---|---|
| 运行环境 | LiveContainer（LC 本体为开发签名） |
| iOS | **26.0 – 27.3 (RC)** |
| 微信 | 8.0.81，且已登录过至少一次 |
| 设备 | 未越狱 iPhone 直板机 |

---

## 它做什么

微信 8.0.81 的液态玻璃由一个 AB 实验开关控制：

```objc
+[WCUIConfig isLiquidGlassRedesignEnabled]
  = [DeviceInfo isiPhoneDuo] || [[WCLiquidGlassRedesignState sharedState] enabled]
```

`enabled` 在每次冷启动进入主界面时由 `-[CAppViewControllerManager openMainFrameFirstStep:]`
调用 `+[WCUIConfig updateLiquidGlassRedesignForAccountLogin:]` 读取，值来自实验 key
`clicfg_ios26_redesign_enabled`。

未灰度的账号本地根本没有这个 key，所以工具要能**插入**新条目：

```
<微信 Data 容器>/Library/WechatPrivate/<MD5(用户名)>/mmexpt/
  exptappkey.cache    key -> exptId
  exptappitem.cache   exptId -> MMExptItem（值在 exptArgs）
```

两个 map 各写一条，微信就认为自己「被下发」了这个实验。关开关时还原到第一次修改前。

---

## 沙盒层（hotd0g）

```
NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
  └─ resolveBookmarkData:completion:（缺少 VCAccessSpecifier 检查）
       └─ 把载体书签里的 0x2070 记录换成伪造的 fp: 标识符
          → PhotosFileProvider 相对穿越 / LocalStorage fid=<inode>
          → sandbox_extension_consume
```

授权路线按序尝试，每条都用 `opendir/open` 实测：

1. PhotosFileProvider 路径穿越（可达 `Containers` / `Media`）；
2. FileProvider.LocalStorage `fid=<inode>`（`Library` 等）；
3. 普通书签解析。

载体（真实 `fp:` 来源）全自动：

1. 本 App 的 `Documents/载体.txt`（LC 里就是 FileProvider 域）；
2. `/private/var/mobile/Library/Mobile Documents`、`com~apple~CloudDocs`；
3. 本 App 的 iCloud 容器、App Group 的 `File Provider Storage`。

文件访问层（载体发现、inode walk、容器身份识别）参考 `iOSVNNews/M7C10` 的 `WQHotd0gBridge`。

---

## 使用

1. **完全退出微信**（上滑清掉后台）。
2. LiveContainer → 导入 IPA → 启动 WCDuoGlass。
3. 「诊断」→「检测后端能力」，期望：

   ```
   运行环境：LiveContainer 容器
   get-task-allow：1
   连接：成功
   载体：…/Documents/载体.txt → fp 标识符 N 字节
   /private/var/mobile/Containers        ✅
   /private/var/mobile/Media             ✅
   ```

4. 「诊断」→「定位实验目录」，应命中
   `…/Library/WechatPrivate/<MD5>/mmexpt`（`exptappkey.cache`、`exptappitem.cache` 都在）。
5. 「开关」→ 打开（写入并置 1）。
6. **冷启动微信**。

开关语义：

- **开**：key 不存在就插入；已存在就覆盖 item；反复开关不堆重复条目。
- **关**：还原到第一次修改前（原本不存在 → 从两个 map 删掉；原本存在 → 恢复原始 item）。
- **多账号分别操作**：每个账号一份 `mmexpt`。

---

## 诊断

| 项目 | 说明 |
|---|---|
| 后端能力 | 运行环境、环境快照、XPC、载体来源、三条路线实测、最近日志 |
| 定位实验目录 | Phase 0 直查 + 全树扫描兜底（预算/超时保护） |
| 字节级诊断 | 完整 hexdump + 逐偏移结构探测，只读 |
| 写入验证 | 与真实条目逐字段对比，按微信判定条件核对 |
| 备份 | 改写前自动备份到 `Documents/Backups`，最多 10 份 |

排错：

| 现象 | 处理 |
|---|---|
| `运行环境：普通安装` | 没从 LC 启动；回 LiveContainer 打开 |
| `连接：失败 4097 / interrupted` | 确认 LC 本体为开发签名（`get-task-allow=1`），杀掉重开 |
| `没有可用的 FileProvider 载体` | 确认从 LC 启动；确认 `Documents/载体.txt` 存在 |
| 容器找不到 | 微信未安装/未登录；看 `Containers/Data/Application` 是否 ✅ |
| 定位到 mmexpt 但读写失败 | 看三条路线各自的 errno，导出日志 |
| 写入成功但微信没变化 | 微信没完全退出（内存表写回）或服务端同步覆盖；重新开关 |

---

## 构建

源码用 XcodeGen 生成工程（无 entitlements）：

```bash
brew install xcodegen
cd WCDuoGlass-2.1
xcodegen generate
xcodebuild -project WCDuoGlass.xcodeproj -scheme WCDuoGlass \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

预构建 IPA 有两个来源：

- **Releases**：打 `v*` tag 时自动发布（`WCDuoGlass-<版本>-LC-unsigned.ipa`）；
- **Actions**：任意构建的产物，Actions → 最近一次 `build` → 底部 **Artifacts** →
  `WCDuoGlass-unsigned-<run号>`。

---

## 已知限制

- 服务端同步可能覆盖；微信运行中会把内存表写回磁盘。
- 退出登录会强制关闭开关。
- 微信升级后 key / 目录 / PBCoder 结构可能变化。
- 液态玻璃是全局 UI 改动，官方仍在灰度，瑕疵属正常。
- hotd0g 不含 Keychain、TCC、实时 Health。

---

## 许可与致谢

本工程整体按 **GPL-3.0** 授权，见 [LICENSE](LICENSE)。

| 项目 | 用途 | 许可 |
|---|---|---|
| [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g) | 漏洞原理与书签序列化 | GPL-3.0，© 2026 Simon Münch |
| [iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10) | 文件访问层：载体、三条路线、inode、容器身份 | GPL-3.0-or-later |
| [PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass) | 工程骨架、PBCoder 编解码、缓存写入/还原 | GPL-3.0 |

目录：

```
WCDuoGlass-2.1/
├── project.yml              XcodeGen 配置（无 entitlements）
├── Info.plist               UIFileSharingEnabled / LSSupportsOpeningDocumentsInPlace
├── Sources/
│   ├── WCHotd0g.{h,m}       hotd0g 后端：XPC / 书签 / 三条路线 / 自动载体 / 诊断
│   ├── WCSandbox.{h,m}      门面：授权、微信容器定位、mmexpt 发现
│   ├── PBWire.{h,m}         protobuf 线格式解析与重编码
│   ├── ExptStore.{h,m}      扫描、改写、备份、还原、校验
│   ├── ExptInsert.{h,m}     插入 / 幂等写入 / 还原 / hexdump / 验证
│   ├── AppModel.swift       状态与业务逻辑
│   ├── ContentView.swift    UI
│   ├── App.swift
│   └── Bridge.h
├── docs/
│   ├── ARCHITECTURE-HOTD0G.md
│   └── TESTING.md
└── tools/audit.py
```