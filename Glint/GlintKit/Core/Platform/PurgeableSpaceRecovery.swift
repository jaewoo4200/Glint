// GlintCore platform · PurgeableSpaceRecovery: the live PurgeableRecovering over the private CoreServices entry points
// CSDiskSpaceGetRecoveryEstimate / CSDiskSpaceStartRecovery / CSDiskSpaceCancelRecovery (DECISIONS D8-3), resolved
// with dlsym so a macOS without them leaves the task report-only instead of failing to load. The C signatures were
// read from CarbonCore's disassembly on macOS 26.6.2 (docs/engine.md "정리 가능 공간 (D8-3)"):
//
//   int64_t CSDiskSpaceGetRecoveryEstimate(CFURLRef volumeURL);              // bytes, 0 on failure; blocks (XPC)
//   void    CSDiskSpaceStartRecovery(CFURLRef volumeURL, int64_t targetAvailableBytes, void *unused,
//                                    CFUUIDRef *outToken, dispatch_queue_t queue,
//                                    void (^completion)(Boolean reachedTarget, int64_t availableAfter, CFErrorRef error));
//   void    CSDiskSpaceCancelRecovery(CFUUIDRef token);
//
// The second argument is the available capacity to reach, not an amount: the request is current available + amount.
// There is no progress callback, so progress comes from polling the volume's available capacity while it runs.
// Every NULL argument the functions dereference ends in __assert_rtn, and StartRecovery asserts when CacheDelete hands
// back no purge token (its fallback when CacheDelete.framework fails to load), so `isAvailable` also requires
// CacheDeletePurgeSpaceWithInfo to resolve.
import Darwin
import Foundation

public struct PurgeableSpaceRecovery: PurgeableRecovering {
    /// Resolved entry points as addresses (a raw pointer is not Sendable; an address is).
    public struct Symbols: Sendable, Hashable {
        public var estimate: UInt
        public var start: UInt
        public var cancel: UInt
        /// CacheDeletePurgeSpaceWithInfo: StartRecovery's own dependency (see the file header).
        public var purge: UInt

        public init(estimate: UInt = 0, start: UInt = 0, cancel: UInt = 0, purge: UInt = 0) {
            self.estimate = estimate
            self.start = start
            self.cancel = cancel
            self.purge = purge
        }

        public var allPresent: Bool { estimate != 0 && start != 0 && cancel != 0 && purge != 0 }
    }

    /// What CSDiskSpaceStartRecovery's completion reported.
    public struct Result: Sendable, Hashable {
        /// The volume's available capacity ended above the target (the API's own `available > target` check).
        public var reachedTarget: Bool
        public var availableAfter: ByteCount
        public var errorDescription: String?

        public init(reachedTarget: Bool, availableAfter: ByteCount, errorDescription: String? = nil) {
            self.reachedTarget = reachedTarget
            self.availableAfter = availableAfter
            self.errorDescription = errorDescription
        }
    }

    public enum Event: Sendable, Hashable {
        case started(availableBefore: ByteCount, targetAvailable: ByteCount)
        case progress(PurgeableRecoveryProgress)
        case completed(Result)
        /// The volume's available capacity could not be read, so no target could be set and nothing was started.
        case failed(reason: String)
    }

    /// Progress bookkeeping over available-capacity readings: monotonic while running, the measured gain at the end.
    public struct Bookkeeping: Sendable, Hashable {
        public let availableBefore: ByteCount
        public private(set) var reported: ByteCount = 0
        public private(set) var finished = false

        public init(availableBefore: ByteCount) {
            self.availableBefore = availableBefore
        }

        /// A poll while the recovery runs; nil when there is nothing new (no growth, or already finished).
        public mutating func poll(available: ByteCount) -> PurgeableRecoveryProgress? {
            guard !finished else { return nil }
            let recovered = available - availableBefore
            guard recovered > reported else { return nil }
            reported = recovered
            return PurgeableRecoveryProgress(recoveredBytes: recovered, finished: false)
        }

        /// The completion: the gain is the API's after-reading minus the reading before (never negative).
        public mutating func complete(availableAfter: ByteCount) -> PurgeableRecoveryProgress? {
            guard !finished else { return nil }
            finished = true
            reported = max(0, availableAfter - availableBefore)
            return PurgeableRecoveryProgress(recoveredBytes: reported, finished: true)
        }
    }

    public static let frameworkPath = "/System/Library/Frameworks/CoreServices.framework/CoreServices"
    public static let cacheDeletePath = "/System/Library/PrivateFrameworks/CacheDelete.framework/CacheDelete"
    /// How often the volume's available capacity is read while a recovery runs.
    public static let pollInterval: DispatchTimeInterval = .seconds(1)
    public let symbols: Symbols

    public init() {
        symbols = Self.resolve()
    }

    public init(symbols: Symbols) {
        self.symbols = symbols
    }

    public var isAvailable: Bool { symbols.allPresent }

    // MARK: Pure adapters

    /// The estimate as the model sees it: the API's 0-on-failure and any negative value read as nothing purgeable.
    public static func estimateBytes(raw: Int64) -> ByteCount { max(0, raw) }

    /// StartRecovery's second argument: the available capacity to reach (saturating, never below the current one).
    public static func targetAvailable(current: ByteCount, requested: ByteCount) -> ByteCount {
        let (sum, overflow) = current.addingReportingOverflow(max(0, requested))
        return overflow ? .max : sum
    }

    public static func result(reachedTarget: Bool, availableAfter: Int64, errorDescription: String?) -> Result {
        Result(reachedTarget: reachedTarget, availableAfter: max(0, availableAfter), errorDescription: errorDescription)
    }

    // MARK: Live calls

    public func estimate(volumePath: String) async -> ByteCount? {
        guard isAvailable else { return nil }
        let address = symbols.estimate
        // CacheDeleteCopyPurgeableSpaceWithInfo is a synchronous XPC round trip: keep it off the cooperative pool.
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let function = unsafeBitCast(UnsafeRawPointer(bitPattern: address), to: EstimateFunction.self)
                continuation.resume(returning: Self.estimateBytes(raw: function(Self.volumeURL(volumePath))))
            }
        }
    }

    public func recover(volumePath: String, requestedBytes: ByteCount) -> AsyncStream<PurgeableRecoveryProgress> {
        AsyncStream { continuation in
            guard isAvailable else {
                continuation.finish()
                return
            }
            let session = RecoverySession(symbols: symbols, volumePath: volumePath, requestedBytes: requestedBytes) { event in
                switch event {
                case .progress(let progress): continuation.yield(progress)
                case .started, .completed: break
                case .failed: continuation.finish()
                }
            } finish: {
                continuation.finish()
            }
            continuation.onTermination = { _ in session.terminate() }
            session.start()
        }
    }

    /// `recover` with the API's own start and completion details (the dev tool prints them).
    public func events(volumePath: String, requestedBytes: ByteCount) -> AsyncStream<Event> {
        AsyncStream { continuation in
            guard isAvailable else {
                continuation.yield(.failed(reason: "CSDiskSpace entry points missing"))
                continuation.finish()
                return
            }
            let session = RecoverySession(symbols: symbols, volumePath: volumePath, requestedBytes: requestedBytes) { event in
                continuation.yield(event)
                if case .failed = event { continuation.finish() }
            } finish: {
                continuation.finish()
            }
            continuation.onTermination = { _ in session.terminate() }
            session.start()
        }
    }

    public static func resolve() -> Symbols {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY | RTLD_NOLOAD) ?? dlopen(frameworkPath, RTLD_LAZY) else { return Symbols() }
        func address(_ handle: UnsafeMutableRawPointer, _ name: String) -> UInt { dlsym(handle, name).map { UInt(bitPattern: $0) } ?? 0 }
        let purge = (dlopen(cacheDeletePath, RTLD_LAZY | RTLD_NOLOAD) ?? dlopen(cacheDeletePath, RTLD_LAZY)).map { address($0, "CacheDeletePurgeSpaceWithInfo") } ?? 0
        return Symbols(estimate: address(handle, "CSDiskSpaceGetRecoveryEstimate"),
                       start: address(handle, "CSDiskSpaceStartRecovery"),
                       cancel: address(handle, "CSDiskSpaceCancelRecovery"),
                       purge: purge)
    }

    static func volumeURL(_ path: String) -> CFURL { URL(filePath: path, directoryHint: .isDirectory) as CFURL }

    /// The same key CSDiskSpace judges success by (NSURLVolumeAvailableCapacityKey), read uncached.
    static func availableCapacity(_ path: String) -> ByteCount? {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(ByteCount.init)
    }

    typealias EstimateFunction = @convention(c) (CFURL) -> Int64
    typealias Completion = @convention(block) (DarwinBoolean, Int64, Unmanaged<CFError>?) -> Void
    typealias StartFunction = @convention(c) (CFURL, Int64, UnsafeRawPointer?, UnsafeMutablePointer<Unmanaged<CFUUID>?>?,
                                              DispatchQueue, Completion) -> Void
    typealias CancelFunction = @convention(c) (CFUUID) -> Void
}

/// One running recovery. Every mutable field is touched only on `queue`, which is also the queue the completion is
/// delivered on, so the token is retained before CSDiskSpace can drop it and cancel never races the completion.
/// The completion block retains the session, which keeps the volume URL and the token alive for as long as
/// CSDiskSpace may still use them (its blocks capture both unretained).
private final class RecoverySession: @unchecked Sendable {
    typealias Event = PurgeableSpaceRecovery.Event

    private let queue = DispatchQueue(label: "app.glint.purgeable-recovery")
    private let symbols: PurgeableSpaceRecovery.Symbols
    private let volumePath: String
    private let volumeURL: CFURL
    private let requestedBytes: ByteCount
    private let emit: @Sendable (Event) -> Void
    private let finish: @Sendable () -> Void
    private var bookkeeping = PurgeableSpaceRecovery.Bookkeeping(availableBefore: 0)
    private var token: CFUUID?
    private var timer: (any DispatchSourceTimer)?
    private var done = false

    init(symbols: PurgeableSpaceRecovery.Symbols, volumePath: String, requestedBytes: ByteCount,
         emit: @escaping @Sendable (Event) -> Void, finish: @escaping @Sendable () -> Void) {
        self.symbols = symbols
        self.volumePath = volumePath
        volumeURL = PurgeableSpaceRecovery.volumeURL(volumePath)
        self.requestedBytes = requestedBytes
        self.emit = emit
        self.finish = finish
    }

    func start() {
        queue.async { [self] in
            guard !done else { return }
            guard let before = PurgeableSpaceRecovery.availableCapacity(volumePath) else {
                done = true
                emit(.failed(reason: "available capacity of \(volumePath) unreadable"))
                return
            }
            bookkeeping = PurgeableSpaceRecovery.Bookkeeping(availableBefore: before)
            let target = PurgeableSpaceRecovery.targetAvailable(current: before, requested: requestedBytes)
            emit(.started(availableBefore: before, targetAvailable: target))
            emit(.progress(PurgeableRecoveryProgress(recoveredBytes: 0, finished: false)))

            let completion: PurgeableSpaceRecovery.Completion = { reached, availableAfter, error in
                // Runs on `queue` (CSDiskSpace dispatch_asyncs it there).
                let description = error.map { CFErrorCopyDescription($0.takeUnretainedValue()) as String }
                self.complete(PurgeableSpaceRecovery.result(reachedTarget: reached.boolValue, availableAfter: availableAfter,
                                                             errorDescription: description))
            }
            let function = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.start), to: PurgeableSpaceRecovery.StartFunction.self)
            var out: Unmanaged<CFUUID>?
            function(volumeURL, target, nil, &out, queue, completion)
            // Untouched (nil) when the volume already has the target free: the completion is queued with no purge.
            token = out?.takeUnretainedValue()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + PurgeableSpaceRecovery.pollInterval, repeating: PurgeableSpaceRecovery.pollInterval)
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stream termination: cancels a recovery still in flight. The token stays retained (see the type comment).
    func terminate() {
        queue.async { [self] in
            guard !done else { return }
            done = true
            timer?.cancel()
            if let token {
                let cancel = unsafeBitCast(UnsafeRawPointer(bitPattern: symbols.cancel), to: PurgeableSpaceRecovery.CancelFunction.self)
                cancel(token)
            }
        }
    }

    private func poll() {
        guard !done, let available = PurgeableSpaceRecovery.availableCapacity(volumePath),
              let progress = bookkeeping.poll(available: available) else { return }
        emit(.progress(progress))
    }

    private func complete(_ result: PurgeableSpaceRecovery.Result) {
        guard !done else { return }
        done = true
        timer?.cancel()
        if let progress = bookkeeping.complete(availableAfter: result.availableAfter) { emit(.progress(progress)) }
        emit(.completed(result))
        finish()
    }
}
