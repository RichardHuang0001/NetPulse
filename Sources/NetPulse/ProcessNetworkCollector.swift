import Foundation
import Darwin

/// 进程网络采集原始单一样本
public struct ProcessRawSample: Sendable {
    public let processName: String   // 进程名（如 "WeChat", "Lark Helper"）
    public let pid: Int32            // 进程 PID
    public let bytesIn: UInt64       // 累计输入字节
    public let bytesOut: UInt64      // 累计输出字节

    public init(processName: String, pid: Int32, bytesIn: UInt64, bytesOut: UInt64) {
        self.processName = processName
        self.pid = pid
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Incremental parser for `nettop -P -n -t external -L 0 -J bytes_in,bytes_out` CSV output.
struct NettopStreamParser {
    private var lineBuffer = Data()
    private var inBatch = false
    private var batchValid = false
    private var currentBatch: [ProcessRawSample] = []
    private var identities = Set<String>()

    mutating func append(data: Data) -> [[ProcessRawSample]] {
        var completed: [[ProcessRawSample]] = []
        lineBuffer.append(data)

        while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer[..<newlineIndex]
            lineBuffer.removeSubrange(...newlineIndex)

            let rawLine = String(decoding: lineData, as: UTF8.self)
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard !line.isEmpty else { continue }

            if Self.isHeaderLine(line) {
                if let finished = flushPendingBatch() {
                    completed.append(finished)
                }
                inBatch = true
                batchValid = true
                currentBatch = []
                identities.removeAll(keepingCapacity: true)
                continue
            }

            guard inBatch else { continue }
            guard batchValid, let sample = Self.parseSampleLine(line, identities: &identities) else {
                batchValid = false
                currentBatch.removeAll(keepingCapacity: true)
                continue
            }
            currentBatch.append(sample)
        }
        return completed
    }

    mutating func flushPendingBatch() -> [ProcessRawSample]? {
        guard inBatch else { return nil }
        let result = batchValid ? currentBatch : nil
        inBatch = false
        batchValid = false
        currentBatch = []
        identities.removeAll(keepingCapacity: true)
        return result
    }

    static func isHeaderLine(_ line: String) -> Bool {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts[0].isEmpty && parts[1] == "bytes_in" && parts[2] == "bytes_out"
    }

    static func parseSampleLine(_ line: String, identities: inout Set<String>) -> ProcessRawSample? {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3,
              let bytesIn = UInt64(parts[1]), let bytesOut = UInt64(parts[2]),
              let dot = parts[0].lastIndex(of: "."),
              let pid = Int32(parts[0][parts[0].index(after: dot)...]), pid >= 0,
              dot != parts[0].startIndex,
              identities.insert(String(parts[0])).inserted else {
            return nil
        }
        return ProcessRawSample(
            processName: String(parts[0][..<dot]),
            pid: pid,
            bytesIn: bytesIn,
            bytesOut: bytesOut
        )
    }
}

/// 基于 macOS 原生 /usr/bin/nettop 的进程级网络流量采集器
/// 支持：
/// 1. `-t external -n` 剥离本地回环（127.0.0.1）重复计费并关闭 DNS 反查
/// 2. 后台冷模式单次快照（-L 1）
/// 3. 面板展开热模式 PTY 常驻流式采样（-L 0），消除反复 fork/exec 开销
public final class ProcessNetworkCollector {
    private let nettopPath = "/usr/bin/nettop"
    private let externalOnly: Bool

    private let streamQueue = DispatchQueue(label: "com.ww.NetPulse.nettopstream", qos: .utility)
    private var streamProcess: Process?
    private var streamMasterFD: Int32 = -1
    private var streamReadSource: DispatchSourceRead?
    private var streamFlushWorkItem: DispatchWorkItem?
    private var streamParser = NettopStreamParser()
    private var streamHandler: (([ProcessRawSample]) -> Void)?

    public init(externalOnly: Bool = true) {
        self.externalOnly = externalOnly
    }

    deinit {
        stopStreaming()
    }

    private func buildArguments(samples: Int, intervalSeconds: Int? = nil) -> [String] {
        var args = ["-P", "-n"]
        if externalOnly {
            args.append(contentsOf: ["-t", "external"])
        }
        args.append(contentsOf: ["-L", "\(samples)"])
        if let intervalSeconds {
            args.append(contentsOf: ["-s", "\(max(1, intervalSeconds))"])
        }
        args.append(contentsOf: ["-J", "bytes_in,bytes_out"])
        return args
    }

    /// 执行一次进程级网络快照采集
    public func collect() -> [ProcessRawSample]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: nettopPath)
        process.arguments = buildArguments(samples: 1)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            // Bound a stalled system helper, and always wait/reap before returning.
            let timeout = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationReason == .exit, process.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else {
                return nil
            }
            return parseNettopOutput(output)
        } catch {
            return nil
        }
    }

    /// Starts a persistent `nettop -L 0` streaming session over a PTY so stdio flushes every sample immediately.
    @discardableResult
    public func startStreaming(intervalSeconds: Int = 2, onSample: @escaping ([ProcessRawSample]) -> Void) -> Bool {
        return streamQueue.sync {
            stopStreamingLocked()

            var master: Int32 = -1
            var slave: Int32 = -1
            guard openpty(&master, &slave, nil, nil, nil) == 0 else { return false }

            var attrs = termios()
            if tcgetattr(slave, &attrs) == 0 {
                attrs.c_lflag &= ~tcflag_t(ECHO)
                attrs.c_oflag &= ~tcflag_t(ONLCR)
                tcsetattr(slave, TCSANOW, &attrs)
            }

            let flags = fcntl(master, F_GETFL)
            if flags >= 0 {
                _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: nettopPath)
            process.arguments = buildArguments(samples: 0, intervalSeconds: intervalSeconds)
            let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
            process.standardOutput = slaveHandle
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                close(slave)
                close(master)
                return false
            }
            close(slave)

            streamProcess = process
            streamMasterFD = master
            streamParser = NettopStreamParser()
            streamHandler = onSample

            let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: streamQueue)
            source.setEventHandler { [weak self] in
                self?.readAvailableFromPTY()
            }
            source.setCancelHandler { [master] in
                close(master)
            }
            source.resume()
            streamReadSource = source
            return true
        }
    }

    public func stopStreaming() {
        streamQueue.sync {
            stopStreamingLocked()
        }
    }

    private func readAvailableFromPTY() {
        guard streamMasterFD >= 0 else { return }
        var chunk = [UInt8](repeating: 0, count: 16384)
        var receivedAny = false

        while true {
            let count = Darwin.read(streamMasterFD, &chunk, chunk.count)
            if count > 0 {
                receivedAny = true
                let completedBatches = streamParser.append(data: Data(chunk[0..<count]))
                for batch in completedBatches {
                    streamFlushWorkItem?.cancel()
                    streamFlushWorkItem = nil
                    streamHandler?(batch)
                }
            } else if count == 0 {
                if let trailing = streamParser.flushPendingBatch() {
                    streamHandler?(trailing)
                }
                stopStreamingLocked()
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                stopStreamingLocked()
                return
            }
        }

        if receivedAny {
            streamFlushWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if let batch = self.streamParser.flushPendingBatch() {
                    self.streamHandler?(batch)
                }
            }
            streamFlushWorkItem = work
            streamQueue.asyncAfter(deadline: .now() + .milliseconds(35), execute: work)
        }
    }

    private func stopStreamingLocked() {
        streamFlushWorkItem?.cancel()
        streamFlushWorkItem = nil
        streamHandler = nil

        if let source = streamReadSource {
            streamReadSource = nil
            streamMasterFD = -1
            source.cancel()
        } else if streamMasterFD >= 0 {
            close(streamMasterFD)
            streamMasterFD = -1
        }

        if let proc = streamProcess {
            streamProcess = nil
            if proc.isRunning {
                let pid = proc.processIdentifier
                kill(pid, SIGTERM)
                let deadline = DispatchTime.now() + .milliseconds(250)
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .utility).async {
                    proc.waitUntilExit()
                    sem.signal()
                }
                if sem.wait(timeout: deadline) == .timedOut, proc.isRunning {
                    kill(pid, SIGKILL)
                    proc.waitUntilExit()
                }
            } else {
                proc.waitUntilExit()
            }
        }
    }

    /// A failed/partial snapshot must never replace the last successful baseline.
    func parseNettopOutput(_ output: String) -> [ProcessRawSample]? {
        var samples: [ProcessRawSample] = []
        var sawHeader = false
        var valid = true
        var identities = Set<String>()
        output.enumerateLines { line, stop in
            guard !line.isEmpty else { return }
            if !sawHeader {
                guard NettopStreamParser.isHeaderLine(line) else {
                    valid = false; stop = true; return
                }
                sawHeader = true
                return
            }
            guard let sample = NettopStreamParser.parseSampleLine(line, identities: &identities) else {
                valid = false; stop = true; return
            }
            samples.append(sample)
        }
        return sawHeader && valid ? samples : nil
    }
}
