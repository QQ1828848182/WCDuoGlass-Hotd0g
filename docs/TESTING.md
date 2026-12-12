# 真机验证清单（2.1 · LiveContainer）

本工具**必须在 LiveContainer 里运行**。下面按顺序跑，能把问题定位到具体环节。

## 0. 前置

- iOS 15.0 – 27.3 RC；
- LiveContainer 本体由**你自己的开发证书**签名（`get-task-allow=1`）；
- 微信 8.0.81 已登录过；
- IPA 已导入 LiveContainer，并从 LC 里启动。

## 1. 后端能力

「诊断」→「检测后端能力」：

| 字段 | 期望 | 不符合时 |
|---|---|---|
| `运行环境` | **LiveContainer 容器** | 显示「普通安装」→ 不是从 LC 启动的，回去用 LC 打开 |
| `get-task-allow` | 1 | 0 → LC 本体不是开发签名 |
| `连接：` | 成功 | 失败 4097 / interrupted → 杀进程重开；仍不行检查 LC 本体签名 |
| `载体：` | `…/Documents/载体.txt → fp 标识符 N 字节` | 没有 → 见下 |
| 授权实测 `Containers` / `Containers/Data/Application` / `Media` | ✅ | ❌ 看括号里的路线与 errno |

载体缺失时（`没有可用的 FileProvider 载体`）：

- 确认是从 LC 启动（LC 的 Documents 才对 Files 暴露，书签才带 `fp:`）；
- 确认 App 自己创建过 `Documents/载体.txt`（启动即建）；
- 若 LC 版本较老、Documents 不在 FileProvider 域里，本版没有手动选文件的入口，需要更新 LC 或换用新版 LC。

## 2. 定位实验目录

期望日志：

```
微信容器：/private/var/mobile/Containers/Data/Application/<UUID> → 可访问（Photos 穿越）
直接定位命中：…/Library/WechatPrivate/<MD5>/mmexpt（exptappkey.cache 在，exptappitem.cache 在）
── 直接定位完成 ──
```

异常：

- `hotd0g 枚举 Application 失败` → 回看第 1 步的 Containers 授权；
- 直接定位未命中且扫描跑完 → 冷启动微信进主界面一次、清后台、重试；
- 扫描超时/预算用尽 → 日志会写「无法断定 mmexpt 不存在」，不是结论。

## 3. 扫描与开关

1. 「开关」页看状态（「本地缓存里没有这个 key」= 关）；
2. 打开开关 → 日志出现插入/覆盖 + 写入验证；
3. **完全退出微信** → 冷启动 → 看底栏是否液态玻璃。

失败自动动作：写入被拒 → 自动字节级诊断；写入成功 → 自动 verify。

## 4. 还原

关闭开关 → 回到第一次修改前；再扫描确认 key 不存在（或原值恢复）。

## 5. 需要回报的信息

- 第 1 步完整报告（含最近日志）；
- 第 2 步容器结构与耗时；
- 写入失败时的 hexdump 头部 + 解析结果；
- iOS 版本 / 微信版本 / LiveContainer 版本与签名方式。

## 已知会失败的情形

- 不在 LC 里运行 → XPC 被内核中断；
- LC 本体不是开发签名（`get-task-allow=0`）→ 同上；
- 微信未完全退出 → 写入被内存表覆盖；
- 微信升级到非 8.0.81 → key / 目录 / PBCoder 结构可能变；
- iOS 高于 27.3 RC → 漏洞可能已被修。