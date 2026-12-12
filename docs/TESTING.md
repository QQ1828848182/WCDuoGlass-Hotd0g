# 真机验证清单（2.0 · hotd0g）

本工程在 Linux 上只做了静态自检，**没有真机验证过**。下面按顺序跑一遍，能把问题定位到具体环节。

## 0. 前置

- iOS 15.0 – 27.3 RC，未越狱；
- 微信 8.0.81 已登录过；
- 设备上「文件」App 里 **iCloud 云盘已启用**（载体来源）；
- 安装前完全退出微信。

## 1. 后端能力

点「检测后端能力」，报告里逐项看：

| 字段 | 期望 | 不符合时 |
|---|---|---|
| `com.apple.developer.siri` | 有 | 没有 → 换 `WCDuoGlass.entitlements` 重签；若签名工具不支持，用 `-nosiri` 并接受可能 4097 |
| `mach-lookup sandbox_check` | 0 或 -1 | > 0 表示 sandbox 直接拒了 mach-lookup，通常还是 entitlement 问题 |
| `VoiceShortcuts XPC` | 成功 | 4097 → 见上；超时 → 重开 App 再试 |
| `FileProvider 载体` | 载体路径 + blob 长度 | 「没有可用的 FileProvider 载体」→ 去「文件」App 打开 iCloud 云盘，或登录 iCloud 后重试 |
| `授权实测` → `Containers` / `Containers/Data/Application` | ✅ | ❌ 看括号里的 errno / 失败原因（photos / fid / plain 三段） |
| `Media` | ✅ | 同上 |
| `Shared/AppGroup` | ✅ 或 ❌ | 不影响主流程 |

## 2. 定位实验目录

点「定位实验目录」。期望日志：

```
微信容器：/private/var/mobile/Containers/Data/Application/<UUID> → 可访问（Photos 穿越）
授权容器根 … → Photos 穿越
  直接定位命中：…/Library/WechatPrivate/<MD5>/mmexpt（exptappkey.cache 在，exptappitem.cache 在）
── 直接定位完成 ──
跳过全树扫描，用时 0.0xxx s
```

异常：

- `hotd0g 枚举 Application 失败` → 回看第 1 步的 Containers 授权；
- 直接定位未命中且扫描跑完 → 微信可能还没落盘实验缓存：冷启动微信进主界面一次、清后台、重试；
- 扫描超时/预算用尽 → 日志会写「无法断定 mmexpt 不存在」，不是结论。

## 3. 扫描与开关

1. 「开关」页先看状态（「本地缓存里没有这个 key」= 当前关）；
2. 打开开关 → 日志应出现插入/覆盖两个 map + 写入验证；
3. 完全退出微信 → 冷启动 → 看底栏是否变成液态玻璃。

失败时的自动动作：

- 写入被拒 → 自动跑字节级诊断（hexdump + 结构探测），把输出留档；
- 写入成功 → 自动跑 verify（逐字段对比真实条目 + 微信判定条件）。

## 4. 还原

关闭开关 → 应回到「第一次修改前」的状态；再次扫描确认 key 不存在（或原值恢复）。

## 5. 需要回报的信息

- 第 1 步的完整报告（含最近日志）；
- 第 2 步的容器结构与耗时；
- 如果写入失败：诊断里的 hexdump 头部 512 字节 + 解析结果；
- 设备型号 / iOS 版本 / 微信版本 / 签名方式（AltStore、SideStore、Esign、Feather、Xcode）。

## 已知会失败的情形

- 设备从未启用 iCloud Drive / 文件 App → 没有 carrier，整套链无法启动；
- 签名无 Siri 且 siriactionsd 要求它 → 4097；
- 微信未完全退出 → 写入被内存表覆盖；
- 微信升级到非 8.0.81 → key / 目录 / PBCoder 结构都可能变；
- iOS 高于 27.3 RC → 漏洞可能已被修。