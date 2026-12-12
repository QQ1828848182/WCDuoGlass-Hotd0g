# WCDuoGlass 2.1

在**非 iPhone Duo 的直板机**上，用数据层方式打开微信 8.0.81 的液态玻璃界面。
不注入 dylib、不重签微信、不越狱，只改微信本地的实验缓存。

> 依赖 iOS 沙盒逃逸漏洞，会改写微信私有数据。风险自负，仅用于技术研究。

## 前提

| 项 | 要求 |
|---|---|
| 运行环境 | **必须在 LiveContainer 里运行**（LC 本体用你自己的开发证书签） |
| iOS | 26.0 – 27.3 (RC) |
| 微信 | 8.0.81，已登录过至少一次 |
| 设备 | 未越狱 iPhone 直板机 |

把 IPA 导入 LiveContainer 从 LC 启动即可。**无需给这个 App 单独签名，也无需任何证书能力或描述文件。**

为什么必须是 LC：

1. hotd0g 要连 `com.apple.siri.VoiceShortcuts.xpc`，iOS 按调用方签名身份核对；普通侧载签名会在 `resume` 时被内核中断（`interrupted` / 4097）。
2. LC 让 Guest App 运行在继承 **开发签名（`get-task-allow=1`）** 的进程里，XPC 可用。
3. LC 的共享容器使 App 的 `Documents` 处于 Files 的 FileProvider 域，hotd0g 所需的真实 `fp:` 载体能自动取得。

## 原理

微信液态玻璃由实验 key `clicfg_ios26_redesign_enabled` 控制，冷启动进入主界面时读取。
未灰度账号的本地缓存没有这个 key，因此工具向以下两个文件各插入一条：

```
<微信 Data 容器>/Library/WechatPrivate/<MD5(用户名)>/mmexpt/
  exptappkey.cache    key -> exptId
  exptappitem.cache   exptId -> MMExptItem（值在 exptArgs）
```

关闭开关时还原到第一次修改前。

### 沙盒层

```
NSXPCConnection → com.apple.siri.VoiceShortcuts.xpc
  └─ resolveBookmarkData:（缺少 VCAccessSpecifier 检查）
       └─ 把载体书签的 0x2070 记录换成伪造 fp: 标识符
          → PhotosFileProvider 穿越 / LocalStorage fid=<inode>
          → sandbox_extension_consume
```

- 授权路线（按序，均以 `opendir/open` 实测）：Photos 穿越 → `fid=<inode>` → 普通书签。
- 载体来源（全自动）：`Documents/载体.txt` → 系统 `Mobile Documents` → 本 App iCloud 容器 / App Group 的 `File Provider Storage`。

## 使用

1. 完全退出微信（上滑清后台）。
2. LiveContainer → 导入 IPA → 启动。
3. 诊断 →「检测后端能力」，应为：

   ```
   运行环境：LiveContainer 容器    get-task-allow：1    连接：成功
   载体：…/Documents/载体.txt → fp 标识符 N 字节
   /private/var/mobile/Containers ✅   /private/var/mobile/Media ✅
   ```

4. 诊断 →「定位实验目录」，应命中 `…/Library/WechatPrivate/<MD5>/mmexpt`。
5. 开关 → 打开。
6. 冷启动微信。

开关语义：开 = 无则插入、有则覆盖；关 = 还原到第一次修改前；多账号需分别操作。

## 诊断与排错

| 工具 | 说明 |
|---|---|
| 后端能力 | 运行环境、XPC、载体来源、三条路线实测 |
| 定位实验目录 | Phase 0 直查 + 全树扫描兜底（预算/超时保护） |
| 字节级诊断 | hexdump + 结构探测，只读 |
| 写入验证 | 与真实条目逐字段对比 |
| 备份 | 改写前自动备份，最多 10 份 |

| 现象 | 处理 |
|---|---|
| `运行环境：普通安装` | 没从 LC 启动 |
| `连接：失败 4097 / interrupted` | 确认 LC 本体为开发签名，杀掉重开 |
| `没有可用的 FileProvider 载体` | 确认从 LC 启动、`Documents/载体.txt` 存在 |
| 容器找不到 | 微信未安装或未登录 |
| mmexpt 可定位但读写失败 | 看三条路线 errno 并导出日志 |
| 写入成功但微信无变化 | 微信未完全退出或服务端同步覆盖，重新开关 |

## 构建与发布

```bash
brew install xcodegen && xcodegen generate
xcodebuild -project WCDuoGlass.xcodeproj -scheme WCDuoGlass \
  -sdk iphoneos -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

- push `main` → 只产 Actions Artifact（`WCDuoGlass-unsigned-<run号>`）。
- push `v*` tag → 自动创建 Release，资产 `WCDuoGlass-<版本>-LC-unsigned.ipa`。

## 限制

服务端同步或微信运行时的内存表写回可能覆盖；退出登录会强制关闭；微信升级后结构可能变化；液态玻璃为全局 UI 改动，灰度期瑕疵属正常；不含 Keychain、TCC、实时 Health。

## 许可

GPL-3.0。基于 [lostfnm/hotd0g](https://github.com/lostfnm/hotd0g)（漏洞与书签序列化）、
[iOSVNNews/M7C10](https://github.com/iOSVNNews/M7C10)（文件访问层）、
[PIE-xu/WCDuoGlass](https://github.com/PIE-xu/WCDuoGlass)（工程骨架与 PBCoder 编解码）。

```
Sources/  WCHotd0g（后端） WCSandbox（门面） PBWire（protobuf）
          ExptStore（缓存读写） ExptInsert（插入/还原） AppModel / ContentView（UI）
docs/     ARCHITECTURE-HOTD0G.md  TESTING.md
```