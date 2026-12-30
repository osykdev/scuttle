import Darwin
import Foundation

public struct MachMemoryStatsInput: Sendable, Equatable {
    public let totalBytes: UInt64
    public let pageSize: UInt64
    public let internalPages: UInt64
    public let purgeablePages: UInt64
    public let wiredPages: UInt64
    public let compressedPages: UInt64
    public let swapUsedBytes: UInt64
    public let kernelPressureLevel: Int32?

    public init(
        totalBytes: UInt64,
        pageSize: UInt64,
        internalPages: UInt64,
        purgeablePages: UInt64,
        wiredPages: UInt64,
        compressedPages: UInt64,
        swapUsedBytes: UInt64,
        kernelPressureLevel: Int32?
    ) {
        self.totalBytes = totalBytes
        self.pageSize = pageSize
        self.internalPages = internalPages
        self.purgeablePages = purgeablePages
        self.wiredPages = wiredPages
        self.compressedPages = compressedPages
        self.swapUsedBytes = swapUsedBytes
        self.kernelPressureLevel = kernelPressureLevel
    }
}

public enum MemoryCalculator {
    public static func compute(_ input: MachMemoryStatsInput) -> MemorySnapshot {
        let appPages = input.internalPages > input.purgeablePages
            ? (input.internalPages - input.purgeablePages)
            : 0
        let appBytes = appPages &* input.pageSize
        let wiredBytes = input.wiredPages &* input.pageSize
        let compressedBytes = input.compressedPages &* input.pageSize
        let rawUsed = appBytes &+ wiredBytes &+ compressedBytes
        let usedBytes = input.totalBytes > 0 ? min(rawUsed, input.totalBytes) : rawUsed

        let pressure: MemoryPressure
        if let level = input.kernelPressureLevel {
            switch level {
            case 4...:
                pressure = .critical
            case 2, 3:
                pressure = .warn
            default:
                pressure = .normal
            }
        } else {
            let ratio = input.totalBytes > 0 ? Double(usedBytes) / Double(input.totalBytes) : 0
            if ratio >= 0.88 {
                pressure = .critical
            } else if ratio >= 0.72 {
                pressure = .warn
            } else {
                pressure = .normal
            }
        }

        return MemorySnapshot(
            totalBytes: input.totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            swapUsedBytes: input.swapUsedBytes,
            pressure: pressure
        )
    }
}

public struct MachMemoryCollector: MemoryCollecting {
    public init() {}

    public func collectMemory() async -> MemorySnapshot {
        let total = Self.readTotalMemory()
        let pageSize = Self.readPageSize()
        let vmStats = Self.readVMStatistics()
        let swapUsed = Self.readSwapUsed()
        let pressureLevel = Self.readKernelPressureLevel()

        let input = MachMemoryStatsInput(
            totalBytes: total,
            pageSize: pageSize,
            internalPages: UInt64(vmStats.internal_page_count),
            purgeablePages: UInt64(vmStats.purgeable_count),
            wiredPages: UInt64(vmStats.wire_count),
            compressedPages: UInt64(vmStats.compressor_page_count),
            swapUsedBytes: swapUsed,
            kernelPressureLevel: pressureLevel
        )
        return MemoryCalculator.compute(input)
    }

    private static func readPageSize() -> UInt64 {
        var pageSize: Int64 = 0
        var size = MemoryLayout<Int64>.size
        if sysctlbyname("hw.pagesize", &pageSize, &size, nil, 0) == 0, pageSize > 0 {
            return UInt64(pageSize)
        }
        return UInt64(max(4096, getpagesize()))
    }

    private static func readTotalMemory() -> UInt64 {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname("hw.memsize", &memSize, &size, nil, 0) == 0 else {
            return ProcessInfo.processInfo.physicalMemory
        }
        return memSize
    }

    private static func readVMStatistics() -> vm_statistics64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        let result = withUnsafeMutablePointer(to: &stats) { statsPtr in
            statsPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        return result == KERN_SUCCESS ? stats : vm_statistics64()
    }

    private static func readSwapUsed() -> UInt64 {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else {
            return 0
        }
        return swap.xsu_used
    }

    private static func readKernelPressureLevel() -> Int32? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return nil
        }
        return level
    }
}
