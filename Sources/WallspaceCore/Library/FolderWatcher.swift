import CoreServices
import Foundation

private final class StreamCallbackBox: @unchecked Sendable {
    private weak var watcher: FolderWatcher?
    private var isInvalidated = false

    init(watcher: FolderWatcher) {
        self.watcher = watcher
    }

    func invalidate() {
        isInvalidated = true
        watcher = nil
    }

    func handleEvents(_ paths: [String]) {
        guard !isInvalidated, let watcher else { return }
        watcher.handleEventPathsOnQueue(paths)
    }
}

private final class GenerationState: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }
}

private let folderWatcherEventCallback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
    guard let clientCallBackInfo, numEvents > 0 else { return }
    let box = Unmanaged<StreamCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()

    if let rawPaths = cfArray as? [String] {
        box.handleEvents(rawPaths.filter { !$0.isEmpty })
        return
    }

    let nsArray = cfArray as NSArray
    let limit = min(numEvents, nsArray.count)
    var collected: [String] = []
    collected.reserveCapacity(limit)
    for index in 0..<limit {
        if let path = nsArray[index] as? String, !path.isEmpty {
            collected.append(path)
        }
    }
    box.handleEvents(collected)
}

public final class FolderWatcher: @unchecked Sendable {
    private let debounceSeconds: TimeInterval
    private let onChange: @Sendable ([URL]) -> Void
    private let queue: DispatchQueue
    private let deliveryQueue: DispatchQueue
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let generationState = GenerationState()

    private var activeStream: FSEventStreamRef?
    private var activeCallbackBox: StreamCallbackBox?
    private var pendingDebounceWorkItem: DispatchWorkItem?
    private var pendingPathsSet: Set<String> = []
    private var pendingPathsOrder: [String] = []

    public init(debounceSeconds: TimeInterval = 0.4, onChange: @escaping @Sendable ([URL]) -> Void) {
        self.debounceSeconds = max(0, debounceSeconds)
        self.onChange = onChange
        self.queue = DispatchQueue(label: "com.wallspacelocal.folderwatcher.fsevents", qos: .utility)
        self.deliveryQueue = DispatchQueue(label: "com.wallspacelocal.folderwatcher.delivery", qos: .utility)
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        stop()
    }

    public func watch(folders: [URL]) {
        performOnQueueSync {
            stopStreamLocked()
            _ = generationState.advance()

            let normalizedPaths = normalizedFolderPaths(folders)
            guard !normalizedPaths.isEmpty else {
                return
            }

            let box = StreamCallbackBox(watcher: self)
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(box).toOpaque(),
                retain: { info in
                    guard let info else { return nil }
                    _ = Unmanaged<StreamCallbackBox>.fromOpaque(info).retain()
                    return UnsafeRawPointer(info)
                },
                release: { info in
                    guard let info else { return }
                    Unmanaged<StreamCallbackBox>.fromOpaque(info).release()
                },
                copyDescription: nil
            )

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagNoDefer
            )
            let latency = CFTimeInterval(min(max(debounceSeconds * 0.5, 0.05), 0.25))

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                folderWatcherEventCallback,
                &context,
                normalizedPaths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                flags
            ) else {
                box.invalidate()
                return
            }

            // Retain box until after FSEventStreamInvalidate and FSEventStreamRelease complete.
            self.activeCallbackBox = box
            self.activeStream = stream

            FSEventStreamSetDispatchQueue(stream, queue)
            if !FSEventStreamStart(stream) {
                stopStreamLocked()
            }
        }
    }

    public func stop() {
        _ = generationState.advance()
        performOnQueueSync {
            stopStreamLocked()
        }
    }

    fileprivate func handleEventPathsOnQueue(_ paths: [String]) {
        guard activeStream != nil else { return }

        var hasPaths = !pendingPathsOrder.isEmpty
        for path in paths where !path.isEmpty {
            if pendingPathsSet.insert(path).inserted {
                pendingPathsOrder.append(path)
            }
            hasPaths = true
        }
        guard hasPaths else { return }

        pendingDebounceWorkItem?.cancel()
        let scheduledGeneration = generationState.current()
        let workItem = DispatchWorkItem { [weak self] in
            self?.flushPendingEventsOnQueue(expectedGeneration: scheduledGeneration)
        }
        pendingDebounceWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: workItem)
    }

    private func flushPendingEventsOnQueue(expectedGeneration: UInt64) {
        pendingDebounceWorkItem = nil
        guard activeStream != nil, generationState.current() == expectedGeneration else {
            pendingPathsSet.removeAll()
            pendingPathsOrder.removeAll()
            return
        }
        guard !pendingPathsOrder.isEmpty else { return }

        let urls = pendingPathsOrder.map { URL(fileURLWithPath: $0) }
        pendingPathsSet.removeAll()
        pendingPathsOrder.removeAll()

        let onChange = self.onChange
        let generationState = self.generationState
        deliveryQueue.async {
            guard generationState.current() == expectedGeneration else { return }
            onChange(urls)
        }
    }

    private func stopStreamLocked() {
        pendingDebounceWorkItem?.cancel()
        pendingDebounceWorkItem = nil
        pendingPathsSet.removeAll()
        pendingPathsOrder.removeAll()

        activeCallbackBox?.invalidate()

        if let stream = activeStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            activeStream = nil
        }

        activeCallbackBox = nil
    }

    private func performOnQueueSync(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    private func normalizedFolderPaths(_ folders: [URL]) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for folder in folders {
            let path = MediaFileSupport.canonicalPath(for: folder)
            if !path.isEmpty && seen.insert(path).inserted {
                paths.append(path)
            }
        }
        return paths
    }
}
