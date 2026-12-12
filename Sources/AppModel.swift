import Foundation
import Combine

/// 目标实验 key。微信 8.0.81 反汇编确认：
/// `+[WCUIConfig isLiquidGlassRedesignEnabled]` 在非 Duo 设备上回落到
/// `[[WCLiquidGlassRedesignState sharedState] enabled]`，该值在每次冷启动进入主界面时
/// 由 `[[WCExpt externalIMP] getExpt:key withBoolDef:NO]` 重新读取。
enum ExptTarget: String, CaseIterable, Identifiable, Sendable {
    case liquidGlass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .liquidGlass: "液态玻璃主开关"
        }
    }

    var key: String {
        switch self {
        case .liquidGlass: WCExptKeyLiquidGlass
        }
    }

    var note: String {
        switch self {
        case .liquidGlass:
            "控制标签栏、返回控件、输入框等是否走悬浮玻璃样式。这是主开关。"
        }
    }
}

/// 跨线程传递用的值类型快照。ObjC 的 WCExptHit 不满足 Sendable，所以在这里转一道。
struct HitInfo: Identifiable, Sendable {
    let id: String
    let fileName: String
    let filePath: String
    let key: String
    let keyOffset: UInt
    let currentValue: String?
    let valueOffset: UInt
    let valueLength: UInt
    let candidateCount: UInt
    let context: String?

    init(_ hit: WCExptHit) {
        id = "\(hit.fileName)#\(hit.keyOffset)"
        fileName = hit.fileName
        filePath = hit.filePath
        key = hit.key
        keyOffset = hit.keyOffset
        currentValue = hit.currentValue
        valueOffset = hit.valueOffset
        valueLength = hit.valueLength
        candidateCount = hit.candidateCount
        context = hit.context
    }

    /// 还原成 ObjC 对象，供改写接口使用。
    func makeHit() -> WCExptHit {
        let hit = WCExptHit()
        hit.fileName = fileName
        hit.filePath = filePath
        hit.key = key
        hit.keyOffset = keyOffset
        hit.currentValue = currentValue
        hit.valueOffset = valueOffset
        hit.valueLength = valueLength
        hit.candidateCount = candidateCount
        hit.context = context
        return hit
    }
}

@MainActor
final class AppModel: ObservableObject {
    // 诊断
    @Published var systemDescription = ""
    @Published var sandboxReady = false
    @Published var carrierReady = false
    @Published var backendStatus = ""
    @Published var carrierFileURL: URL?
    @Published var exptDirectories: [String] = []
    @Published var selectedDirectory: String?

    // 开关
    @Published var target: ExptTarget = .liquidGlass
    @Published var hits: [HitInfo] = []
    @Published var switchOn = false
    @Published var switchStatus = "尚未读取状态"
    @Published var switchLoaded = false

    // 备份
    @Published var backups: [String] = []

    // 日志与状态
    @Published var log = ""
    @Published var busy = false
    @Published var lastError: String?

    private static let carrierKey = "wcduoglass.carrierBookmark"

    init() {
        let info = ProcessInfo.processInfo
        systemDescription = "\(info.operatingSystemVersionString) · \(Self.deviceModel())"
        refreshBackups()
        prepareCarrierFile()
        restoreCarrier()
    }

    /// 在 Documents 里放一个「载体.txt」：打开 UIFileSharingEnabled 后它会出现在
    /// 「文件 → 我的 iPhone → 微信玻璃开关」里，用选择器选它就能拿到 FileProvider 书签。
    private func prepareCarrierFile() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent("载体.txt")
        if !fm.fileExists(atPath: url.path) {
            try? "WCDuoGlass carrier file\n".write(to: url, atomically: true, encoding: .utf8)
        }
        carrierFileURL = url
    }

    /// 恢复上次用户选择的载体书签（App 自己保存的 NSData）。
    private func restoreCarrier() {
        guard let data = UserDefaults.standard.data(forKey: Self.carrierKey) else { return }
        var why: NSString?
        if WCHDSetCarrierBookmark(data, &why) {
            carrierReady = true
        } else {
            append("已保存的载体书签不可用：\(why as String? ?? "未知")")
        }
    }

    /// 用「文件」App 里选中的文件当载体：生成书签 → 取出真实 fp: 标识符。
    func applyCarrier(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let bookmark = try? url.bookmarkData(options: [],
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else {
            lastError = "生成书签失败"
            appendSection("载体", "无法为 \(url.lastPathComponent) 生成书签")
            return
        }

        var why: NSString?
        if WCHDSetCarrierBookmark(bookmark, &why) {
            UserDefaults.standard.set(bookmark, forKey: Self.carrierKey)
            carrierReady = true
            lastError = nil
            appendSection("载体", "已记录用户选择的载体：\n\(url.path)")
            Task { await probeSandbox() }
        } else {
            lastError = "载体不可用"
            appendSection("载体", "这个文件的书签里没有 FileProvider 标识符：\n\(why as String? ?? "未知")")
        }
    }

    private static func deviceModel() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    // MARK: - 日志

    private func append(_ text: String) {
        if !log.isEmpty { log += "\n" }
        log += text
    }

    private func appendSection(_ title: String, _ body: String) {
        append("── \(title) ──")
        append(body.isEmpty ? "(空)" : body)
    }

    func clearLog() {
        log = ""
        lastError = nil
    }

    // MARK: - 诊断

    /// 探测 hotd0g 后端：连接 VoiceShortcuts XPC、定位 FileProvider 载体、实测三条路线。
    ///
    /// hotd0g 不需要 App Group，也不依赖 containermanagerd 的查询令牌：
    /// 它利用 siriactionsd 的 `resolveBookmarkData:completion:`（缺少 VCAccessSpecifier 检查），
    /// 把书签里的 fp: 标识符换成 PhotosFileProvider 相对穿越 / LocalStorage fid=<inode>。
    /// 若签名里没有 com.apple.developer.siri，XPC 可能返回 4097。
    func probeSandbox() async {
        busy = true
        defer { busy = false }
        let result: (Bool, String) = await Task.detached {
            var report: NSString?
            let ok = WCBackendProbe(&report)
            return (ok, report as String? ?? "（无诊断输出）")
        }.value
        sandboxReady = result.0
        carrierReady = WCHDHasCarrier()
        backendStatus = WCBackendStatus()
        appendSection("后端能力（hotd0g）", result.1)
        if !result.0 { lastError = "hotd0g 后端不可用" }
    }

    /// 定位微信的 mmexpt 实验目录。
    func locateDirectories() async {
        busy = true
        defer { busy = false }
        let result: ([String], String) = await Task.detached {
            var diag: NSString?
            let dirs = WCExptDirectories(&diag)
            return (dirs, diag as String? ?? "")
        }.value

        exptDirectories = result.0
        if let current = selectedDirectory, !result.0.contains(current) {
            selectedDirectory = result.0.first
        } else if selectedDirectory == nil {
            selectedDirectory = result.0.first
        }
        appendSection("定位实验目录", result.1)
        lastError = result.0.isEmpty ? "没有找到 mmexpt 目录" : nil
    }

    // MARK: - 扫描与改写

    func scan() async {
        guard let dir = selectedDirectory else {
            lastError = "先在「诊断」页定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let key = target.key
        let result: ([HitInfo], String) = await Task.detached {
            var diag: NSString?
            let found = WCExptStore.scanKey(key, inDirectory: dir, diagnostic: &diag)
            return (found.map(HitInfo.init), diag as String? ?? "")
        }.value

        hits = result.0
        appendSection("扫描 \(key)", result.1)
        if result.0.isEmpty {
            append("没有命中。这个 key 可能不在本地缓存里，需要走完整编码插入（工具暂不支持）。")
        }
        lastError = result.0.isEmpty ? "未找到实验 key" : nil
    }

    func apply(value: String, to info: HitInfo) async {
        busy = true
        defer { busy = false }
        let result: (Bool, String) = await Task.detached {
            var diag: NSString?
            let success = WCExptStore.applyValue(value, to: info.makeHit(), diagnostic: &diag)
            return (success, diag as String? ?? "")
        }.value

        appendSection("改写 \(info.fileName) @\(info.keyOffset)", result.1)
        if result.0 {
            lastError = nil
            append("完成。请确认微信已完全退出，然后冷启动微信。")
            refreshBackups()
            await scan()
        } else {
            lastError = "改写失败"
        }
    }

    /// 向实验缓存插入一个新条目（key 不存在时用）。
    /// 需要微信完全退出，否则微信会把内存里的实验表写回磁盘覆盖修改。
    func insert(value: String) async {
        guard let dir = selectedDirectory else {
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let key = target.key
        let result: (Bool, String) = await Task.detached {
            let r = WCExptInsert.insertKey(key, value: value, inDirectory: dir)
            return (r.ok, r.log)
        }.value

        appendSection("插入 \(key) = \(value)", result.1)
        if result.0 {
            lastError = nil
            refreshBackups()
            await scan()
        } else {
            lastError = "插入失败"
        }
    }

    // MARK: - 开关（开 = 修改，关 = 还原）

    /// 第一次修改前记录下来的原始状态，用于「关」时精确还原。
    private struct ToggleRecord: Codable {
        var existed: Bool
        var exptId: String
        var itemBase64: String?
    }

    private func recordKey(_ key: String, _ dir: String) -> String {
        "wcduoglass.toggle.\(dir).\(key)"
    }

    private func loadRecord(_ key: String, _ dir: String) -> ToggleRecord? {
        guard let data = UserDefaults.standard.data(forKey: recordKey(key, dir)) else { return nil }
        return try? JSONDecoder().decode(ToggleRecord.self, from: data)
    }

    private func saveRecord(_ record: ToggleRecord, _ key: String, _ dir: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: recordKey(key, dir))
    }

    private func clearRecord(_ key: String, _ dir: String) {
        UserDefaults.standard.removeObject(forKey: recordKey(key, dir))
    }

    /// 读取当前状态，刷新开关位置。
    func refreshSwitchState() async {
        guard let dir = selectedDirectory else {
            switchLoaded = false
            switchStatus = "先在「诊断」页定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let key = target.key
        let state = await Task.detached {
            WCExptInsert.state(forKey: key, inDirectory: dir)
        }.value

        appendSection("读取状态 \(key)", state.log)
        switchLoaded = true
        if !state.exists {
            switchOn = false
            switchStatus = "本地缓存里没有这个 key（当前为关）"
        } else if let value = state.value {
            let on = (Int(value) ?? 0) != 0
            switchOn = on
            switchStatus = "当前值 \(value)（\(on ? "已开启" : "已关闭")）"
        } else {
            switchOn = false
            switchStatus = "key 存在但没读到值，按关闭处理"
        }
    }

    /// 开 = 写入/覆盖为 1；关 = 还原到修改前的状态。
    func setSwitch(_ on: Bool) async {
        guard let dir = selectedDirectory else {
            switchOn = !on
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let key = target.key

        if on {
            // 只在第一次修改时记录原始状态，之后反复开关都还原到同一份原始状态。
            if loadRecord(key, dir) == nil {
                let state = await Task.detached {
                    WCExptInsert.state(forKey: key, inDirectory: dir)
                }.value
                let record = ToggleRecord(
                    existed: state.exists,
                    exptId: state.exptId ?? WCExptInsert.defaultExptId(),
                    itemBase64: state.itemBytes?.base64EncodedString()
                )
                saveRecord(record, key, dir)
                append("已记录修改前状态：\(state.exists ? "原本存在" : "原本不存在")")
            }

            let result: (Bool, String) = await Task.detached {
                let r = WCExptInsert.writeKey(key, value: "1", inDirectory: dir)
                return (r.ok, r.log)
            }.value
            appendSection("开启 \(key)", result.1)
            refreshBackups()
            if !result.0 {
                switchOn = false
                lastError = "开启失败"
                // 解析被拒时，自动附上字节级取证，省一次往返。
                append("写入被拒，自动执行字节级诊断：")
                await diagnose(maxDumpBytes: 2048)
                return
            }
            lastError = nil
            // 写入成功后自动验证：逐字段对比真实条目，按微信判定条件核对。
            await verify()
        } else {
            guard let record = loadRecord(key, dir) else {
                // 没有原始记录（记录被清掉或换了设备）：退而求其次，把值写成 0。
                let result: (Bool, String) = await Task.detached {
                    let r = WCExptInsert.writeKey(key, value: "0", inDirectory: dir)
                    return (r.ok, r.log)
                }.value
                appendSection("关闭 \(key)（没有原始记录，改为写 0）", result.1)
                refreshBackups()
                if !result.0 {
                    switchOn = true
                    lastError = "关闭失败"
                    return
                }
                lastError = nil
                await refreshSwitchState()
                return
            }

            let itemBytes = record.itemBase64.flatMap { Data(base64Encoded: $0) }
            let result: (Bool, String) = await Task.detached {
                let r = WCExptInsert.restoreKey(key,
                                                exptId: record.exptId,
                                                itemBytes: itemBytes,
                                                inDirectory: dir)
                return (r.ok, r.log)
            }.value
            appendSection("还原 \(key)", result.1)
            refreshBackups()
            if !result.0 {
                switchOn = true
                lastError = "还原失败"
                return
            }
            clearRecord(key, dir)
            lastError = nil
        }

        await refreshSwitchState()
    }

    /// 导出某个文件的完整结构，用于人工确认 schema。
    func dump(fileName: String) async {
        guard let dir = selectedDirectory else {
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let path = (dir as NSString).appendingPathComponent(fileName)
        let text: String = await Task.detached {
            var diag: NSString?
            let dumped = WCExptStore.dumpFile(path, maxNodes: 400, diagnostic: &diag)
            return dumped ?? "(读取失败：\(diag as String? ?? "未知"))"
        }.value
        appendSection("结构导出 \(fileName)", text)
    }

    // MARK: - 字节级诊断

    /// 对两个缓存做 hexdump + 逐偏移结构探测。只读，不写任何数据。
    /// - Parameter maxDumpBytes: 每个文件最多 dump 的字节数，0 = 不限。
    func diagnose(maxDumpBytes: UInt = 4096) async {
        guard let dir = selectedDirectory else {
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let text: String = await Task.detached {
            WCExptInsert.diagnoseDirectory(dir, maxDumpBytes: maxDumpBytes)
        }.value
        appendSection("字节级诊断", text)
        lastError = nil
    }

    /// 验证某个 key 的写入结果，并与真实条目逐字段对比。只读。
    func verify() async {
        guard let dir = selectedDirectory else {
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let key = target.key
        let text: String = await Task.detached {
            WCExptInsert.verifyKey(key, inDirectory: dir)
        }.value
        appendSection("写入验证 \(key)", text)
        lastError = nil
    }

    // MARK: - 备份

    func refreshBackups() {
        backups = WCExptStore.listBackups()
    }

    func restore(backup: String) async {
        guard let dir = selectedDirectory else {
            lastError = "先定位实验目录"
            return
        }
        busy = true
        defer { busy = false }
        let result: (Bool, String) = await Task.detached {
            var diag: NSString?
            let success = WCExptStore.restore(fromBackup: backup, toDirectory: dir, diagnostic: &diag)
            return (success, diag as String? ?? "")
        }.value
        appendSection("还原 \(backup)", result.1)
        lastError = result.0 ? nil : "还原未完全成功"
        if result.0 { await scan() }
    }
}
