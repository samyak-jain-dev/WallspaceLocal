import Darwin
import Foundation
import WallspaceCore

public struct SystemStatsSnapshot: Sendable, Equatable {
    public let cpuPercent: Double
    public let memoryMB: Double
    public let cacheBytes: Int64
    public let sampledAt: Date

    public static let empty = SystemStatsSnapshot(
        cpuPercent: 0,
        memoryMB: 0,
        cacheBytes: 0,
        sampledAt: .distantPast
    )

    public init(
        cpuPercent: Double,
        memoryMB: Double,
        cacheBytes: Int64,
        sampledAt: Date
    ) {
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.cacheBytes = cacheBytes
        self.sampledAt = sampledAt
    }
}

public protocol SystemStatsProviding: Sendable {
    func sampleNow() async -> SystemStatsSnapshot
}

public actor SystemStatsMonitor: SystemStatsProviding {
    private struct CPUSample {
        let totalCPUSeconds: Double
        let wallInstant: ContinuousClock.Instant
    }

    private let cacheManager: CacheManager
    private var previousCPUSample: CPUSample?

    public init(cacheManager: CacheManager) {
        self.cacheManager = cacheManager
    }

    public func sampleNow() async -> SystemStatsSnapshot {
        let memoryMB = Self.readProcessMemoryMB()
        let cpuPercent = sampleCPUPercent()
        let cacheBytes = max(0, cacheManager.cacheSizeBytes())

        return SystemStatsSnapshot(
            cpuPercent: cpuPercent,
            memoryMB: memoryMB,
            cacheBytes: cacheBytes,
            sampledAt: Date()
        )
    }

    private func sampleCPUPercent() -> Double {
        let nowInstant = ContinuousClock.now
        guard let currentCPUSeconds = Self.readProcessCPUSeconds() else {
            return 0.0
        }

        defer {
            previousCPUSample = CPUSample(totalCPUSeconds: currentCPUSeconds, wallInstant: nowInstant)
        }

        guard let previous = previousCPUSample else {
            return 0.0
        }

        let deltaCPU = currentCPUSeconds - previous.totalCPUSeconds
        let wallDuration = previous.wallInstant.duration(to: nowInstant)
        let deltaWall = Double(wallDuration.components.seconds)
            + Double(wallDuration.components.attoseconds) / 1_000_000_000_000_000_000.0

        guard deltaWall > 0, deltaCPU.isFinite, deltaWall.isFinite else {
            return 0.0
        }

        let rawPercent = (deltaCPU / deltaWall) * 100.0
        guard rawPercent.isFinite else {
            return 0.0
        }
        return max(0.0, rawPercent)
    }

    private static func readProcessCPUSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            return nil
        }

        let userSeconds = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let systemSeconds = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        let total = userSeconds + systemSeconds
        return total.isFinite ? total : nil
    }

    private static func readProcessMemoryMB() -> Double {
        let task = mach_task_self_

        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let vmResult = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(task, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
            }
        }
        if vmResult == KERN_SUCCESS && vmInfo.phys_footprint > 0 {
            let mb = Double(vmInfo.phys_footprint) / 1_048_576.0
            if mb.isFinite {
                return max(0.0, mb)
            }
        }

        var basicInfo = mach_task_basic_info_data_t()
        var basicCount = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let basicResult = withUnsafeMutablePointer(to: &basicInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
                task_info(task, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &basicCount)
            }
        }
        if basicResult == KERN_SUCCESS && basicInfo.resident_size > 0 {
            let mb = Double(basicInfo.resident_size) / 1_048_576.0
            if mb.isFinite {
                return max(0.0, mb)
            }
        }

        return 0.0
    }
}
