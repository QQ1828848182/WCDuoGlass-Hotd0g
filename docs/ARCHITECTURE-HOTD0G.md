# 2.0 架构：hotd0g 后端

## 调用链

```
SwiftUI (ContentView)
  └─ AppModel.probeSandbox()                    后台线程
       └─ WCBackendProbe(report)                WCSandbox.m
            ├─ WCHDProbe()                      WCHotd0g.m
            │    ├─ HDConnect()                 NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
            │    │    └─ HDProbeConnection()    用自己 tmp 目录的书签探 resolveBookmarkData
            │    └─ HDEnsureCarrier()           找真实 fp blob
            ├─ WCHDDiagnosticReport()           环境 / XPC / 载体 / 三条路线实测 / 日志
            └─ WCWeChatDataContainer()          LSApplicationProxy + hotd0g 枚举 + inode 反查
```

```
AppModel.locateDirectories()
  └─ WCExptDirectories()                       WCSandbox.m
       ├─ WCWeChatDataContainer()
       ├─ WCGrantAccess(container)             → WCHDEnsureAccess()
       ├─ WCDirectMmexptDirectories()          Phase 0：Library/WechatPrivate/<账号>/mmexpt …
       └─ WCScanTree()                         兜底：容器全树扫描（opendir，预算 + 超时）
```

```
AppModel.setSwitch()
  └─ WCExptInsert.writeKey / restoreKey        ExptInsert.m（沿用 1.0.2）
       └─ WCExptStore.readFile / writeData     ExptStore.m
            ├─ WCGrantAccess(mmexpt 目录)      → WCHDEnsureAccess()
            └─ open/openat/read/write          hotd0g 扩展对目录整棵子树生效
```

## 关键文件

| 文件 | 职责 | 来源 |
|---|---|---|
| `WCHotd0g.h/.m` | XPC 连接、书签字节级改写（`0x2070`）、载体发现、Photos / LocalStorage / 普通书签三条路线、诊断 | 改编自 hotd0g `Hotd0gShim.m` 与 M7C10 `WQHotd0gBridge.m` |
| `WCSandbox.h/.m` | 门面：`WCGrantAccess` / `WCReleaseAccess`、微信容器定位、mmexpt 直接定位 + 全树扫描 | 1.0.2 的结构，替换授权与容器定位实现 |
| `ExptStore.*` | mmexpt 文件读写、备份、回读校验 | 1.0.2 未改 |
| `ExptInsert.*` | PBCoder 容器编解码、插入 / 幂等覆盖 / 还原 / hexdump / verify | 1.0.2 未改 |
| `PBWire.*` | protobuf 线格式展平解析与等长改写 | 1.0.2 未改 |

## 授权 API 的形状

1.0.2 的 `WCGrantAccess(path, &method)` 返回 `int64_t` 令牌句柄，用完 `WCReleaseAccess(handle)`。
hotd0g 的扩展由进程持有，没有句柄也不能单独释放，所以 2.0 保持**同样的签名**：

- 成功返回 `0`，失败返回 `-1`；
- `WCReleaseAccess` 变成空实现；
- `method` 输出路线（`Photos 穿越` / `LocalStorage fid` / `普通书签` / `已有权限` …）。

这样 `ExptStore` / `ExptInsert` 一行都不用改。

## 三条路线的判定

每条路线都必须通过 `WCHDIsAccessible()`（真的 `opendir` / `open` 一次）才算成功 ——
「解析返回了 wrapper」不等于「本进程能打开」。失败原因会写进状态与日志：

```
授权 xxxx 失败（photos=解析到 /… 但仍被拒（Operation not permitted），fid=…，plain=…）
```

## 载体

`HDEnsureCarrier()` 只接受**真实的** `fp:` 标识符（`0x2070` 记录以 `fp:/` 开头），
从中取出 blob，然后把整条记录换成伪造的 provider/domain/item 再用 `HDRebuildWithKey` 重建书签。

候选顺序（全自动，不再有手动选文件）：

1. 本 App 的 `Documents/载体.txt` —— 在 LiveContainer 里，Documents 属于 Files 的
   FileProvider 域，书签自带 `fp:` 标识符，这是 2.1 的主路径；
2. `/private/var/mobile/Library/Mobile Documents`、`com~apple~CloudDocs`；
3. 本 App 的 iCloud 容器、App Group 的 `File Provider Storage`。

找不到时状态里会写明各候选的失败原因（常见 `NSCocoaErrorDomain 260`：沙盒里看不到系统 Mobile Documents）。

## 与 1.0.2 的兼容点

- `WCExptDirectories` 的返回语义、日志格式、Phase 0 + 全树扫描、预算/超时逻辑不变；
- 停止条件与「假阴性」修复不变（预算耗尽/超时不会断言 mmexpt 不存在）；
- `WCBackendProbe` 取代了原来的 App Group / 对照组诊断；
- 2.1 起诊断里判定「运行环境：LiveContainer 容器 / 普通安装」，普通安装会明确提示必须放进 LC。

## 尚未验证的部分

- 本工程在 Linux 上只做了静态检查（括号/预处理平衡、符号定义、plist 结构、残留引用）；
- 没有在真机上验证 hotd0g 三条路线与微信 8.0.81 的完整闭环；
- 真机首跑建议顺序：检测后端能力 → 定位实验目录 → 扫描 → 开关 → 冷启动微信。