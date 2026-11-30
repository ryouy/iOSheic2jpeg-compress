import Foundation

public enum GovernorDecision: Sendable, Equatable {
    case proceed
    case wait(reason: String)   // 一時待機(冷却・メモリ回復)
    case stop(reason: String)   // 安全に中断(再開可能)
}

/// 端末の温度・メモリ状況に応じた処理制御。速度より安定性と安全性を優先する。
public protocol ProcessingGovernor: Sendable {
    func evaluate() -> GovernorDecision
    /// 待機中の再確認間隔(秒)と、これを超えて待っても回復しない場合に中断するまでの最大待機(秒)
    var pollInterval: TimeInterval { get }
    var maxWait: TimeInterval { get }
}

public extension ProcessingGovernor {
    var pollInterval: TimeInterval { 5 }
    var maxWait: TimeInterval { 300 }
}

/// メモリ圧迫の監視(DispatchSource)。
public final class MemoryPressureMonitor: @unchecked Sendable {
    public enum Level: Int, Sendable { case normal = 0, warning, critical }
    private let lock = NSLock()
    private var _level: Level = .normal
    private var source: DispatchSourceMemoryPressure?

    public var level: Level { lock.lock(); defer { lock.unlock() }; return _level }

    public init() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .global(qos: .utility))
        src.setEventHandler { [weak self, weak src] in
            guard let self, let e = src?.data else { return }
            self.lock.lock()
            self._level = e.contains(.critical) ? .critical : (e.contains(.warning) ? .warning : .normal)
            self.lock.unlock()
        }
        src.resume(); source = src
    }
    deinit { source?.cancel() }
}

/// 実機用: thermalState と メモリ圧迫、(任意で)低電力モード。
public struct SystemGovernor: ProcessingGovernor {
    private let memory = MemoryPressureMonitor()
    public init() {}

    public func evaluate() -> GovernorDecision {
        switch ProcessInfo.processInfo.thermalState {
        case .critical: return .stop(reason: "thermal.critical")
        case .serious: return .wait(reason: "thermal.serious")
        default: break
        }
        switch memory.level {
        case .critical: return .stop(reason: "memory.critical")
        case .warning: return .wait(reason: "memory.warning")
        case .normal: return .proceed
        }
    }
}

/// 制限なし(テスト・既定)。
public struct NoGovernor: ProcessingGovernor {
    public init() {}
    public func evaluate() -> GovernorDecision { .proceed }
}
