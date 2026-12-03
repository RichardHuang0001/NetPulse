import Foundation

/// Keeps one known-good generation and preserves damaged evidence before replacing it.
/// Callers serialize access on their store queue.
final class LedgerFile<Model: Codable> {
    let url: URL
    private let backupURL: URL
    private var lastGoodData: Data?
    private var writesBlocked = false
    private(set) var recoveryNotice: String?

    init(url: URL) {
        self.url = url
        self.backupURL = url.appendingPathExtension("backup")
    }

    func load() -> Model? {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: url),
           let model = try? JSONDecoder().decode(Model.self, from: data) {
            lastGoodData = data
            return model
        }
        // A missing primary can still be recovered from its last valid generation.
        let existed = fm.fileExists(atPath: url.path)
        if existed {
            let preserved = url.appendingPathExtension("corrupt-" + UUID().uuidString)
            do {
                try fm.copyItem(at: url, to: preserved)
            } catch {
                writesBlocked = true
                NSLog("NetPulse: cannot preserve damaged ledger %@: %@", url.path, error.localizedDescription)
            }
        }
        if let data = try? Data(contentsOf: backupURL),
           let model = try? JSONDecoder().decode(Model.self, from: data) {
            lastGoodData = data
            recoveryNotice = writesBlocked ? "账本已从备份读取，原文件无法保全，暂未保存更新。"
                : (existed ? "账本已从备份恢复；损坏的原文件已保留。" : "账本主文件缺失，已从备份恢复。")
            return model
        }
        if existed {
            recoveryNotice = writesBlocked ? "历史账本无法读取，原文件无法保全，暂未保存更新。" : "历史账本无法读取，原文件已保留；当前用量重新开始统计。"
        }
        return nil
    }

    func save(_ model: Model) throws {
        guard !writesBlocked else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let data = try JSONEncoder().encode(model)
        // Never rotate unvalidated bytes from the on-disk primary into the backup.
        try (lastGoodData ?? data).write(to: backupURL, options: .atomic)
        try data.write(to: url, options: .atomic)
        lastGoodData = data
    }
}
