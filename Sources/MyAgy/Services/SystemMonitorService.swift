import Darwin
import Foundation
import IOKit

struct SystemMetricsSnapshot: Equatable {
    let cpuUsagePercent: Double?
    let memoryUsedBytes: UInt64
    let memoryTotalBytes: UInt64
    let memoryUsagePercent: Double
    let temperatureCelsius: Double?
    let temperatureSource: String?

    var hasHighCPU: Bool {
        guard let cpuUsagePercent else { return false }
        return cpuUsagePercent >= 85.0
    }

    var hasHighMemory: Bool {
        memoryUsagePercent >= 90.0
    }

    var hasHighTemperature: Bool {
        guard let temperatureCelsius else { return false }
        return temperatureCelsius >= 85.0
    }
}

struct StabilizedSystemMetrics: Equatable {
    let snapshot: SystemMetricsSnapshot
    let isHighCPU: Bool
    let isHighMemory: Bool
    let isHighTemperature: Bool
}

/// Applies threshold hysteresis to high-load alerts and short-term retention
/// for transient nil temperature readings so bottom status bar values stay calm.
struct SystemMetricsStabilizer {
    static let cpuEnterHigh: Double = 85.0
    static let cpuExitHigh: Double = 80.0
    static let memoryEnterHigh: Double = 90.0
    static let memoryExitHigh: Double = 85.0
    static let temperatureEnterHigh: Double = 85.0
    static let temperatureExitHigh: Double = 80.0
    static let temperatureFailureThreshold: Int = 3

    private(set) var isHighCPU: Bool = false
    private(set) var isHighMemory: Bool = false
    private(set) var isHighTemperature: Bool = false
    private var lastValidTemperature: (celsius: Double, source: String?)? = nil
    private var consecutiveTempFailures: Int = 0

    mutating func process(_ raw: SystemMetricsSnapshot) -> StabilizedSystemMetrics {
        if let cpu = raw.cpuUsagePercent, cpu.isFinite {
            if isHighCPU {
                if cpu < Self.cpuExitHigh { isHighCPU = false }
            } else if cpu >= Self.cpuEnterHigh {
                isHighCPU = true
            }
        } else {
            isHighCPU = false
        }

        if raw.memoryUsagePercent.isFinite {
            if isHighMemory {
                if raw.memoryUsagePercent < Self.memoryExitHigh { isHighMemory = false }
            } else if raw.memoryUsagePercent >= Self.memoryEnterHigh {
                isHighMemory = true
            }
        } else {
            isHighMemory = false
        }

        let effectiveTemp: Double?
        let effectiveSource: String?
        if let temp = raw.temperatureCelsius, temp.isFinite {
            lastValidTemperature = (temp, raw.temperatureSource)
            consecutiveTempFailures = 0
            effectiveTemp = temp
            effectiveSource = raw.temperatureSource
        } else {
            consecutiveTempFailures += 1
            if let cached = lastValidTemperature, consecutiveTempFailures < Self.temperatureFailureThreshold {
                effectiveTemp = cached.celsius
                effectiveSource = cached.source
            } else {
                lastValidTemperature = nil
                effectiveTemp = nil
                effectiveSource = nil
            }
        }

        if let temp = effectiveTemp {
            if isHighTemperature {
                if temp < Self.temperatureExitHigh { isHighTemperature = false }
            } else if temp >= Self.temperatureEnterHigh {
                isHighTemperature = true
            }
        } else {
            isHighTemperature = false
        }

        let stabilizedSnapshot = SystemMetricsSnapshot(
            cpuUsagePercent: raw.cpuUsagePercent,
            memoryUsedBytes: raw.memoryUsedBytes,
            memoryTotalBytes: raw.memoryTotalBytes,
            memoryUsagePercent: raw.memoryUsagePercent,
            temperatureCelsius: effectiveTemp,
            temperatureSource: effectiveSource
        )
        return StabilizedSystemMetrics(
            snapshot: stabilizedSnapshot,
            isHighCPU: isHighCPU,
            isHighMemory: isHighMemory,
            isHighTemperature: isHighTemperature
        )
    }

    mutating func reset() {
        isHighCPU = false
        isHighMemory = false
        isHighTemperature = false
        lastValidTemperature = nil
        consecutiveTempFailures = 0
    }
}

/// Lightweight native macOS sampler for CPU usage, memory usage, and CPU/SoC temperature.
/// Uses Mach host statistics + IOKit AppleSMC / IOHID without spawning external processes.
/// Must be accessed on a single serial queue (not thread-safe by itself).
final class SystemMonitorService {
    private static let bytesPerGiB: Double = 1_073_741_824.0
    private static let validTempRange: ClosedRange<Double> = 15.0...115.0

    private let hostPort: mach_port_t
    private let pageSizeBytes: UInt64
    private var previousCPUTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    private lazy var smcReader = AppleSMCTemperatureReader()
    private lazy var hidReader = IOHIDTemperatureReader()

    init() {
        let port = mach_host_self()
        self.hostPort = port
        var ps: vm_size_t = 0
        if host_page_size(port, &ps) == KERN_SUCCESS, ps > 0 {
            self.pageSizeBytes = UInt64(ps)
        } else {
            self.pageSizeBytes = UInt64(getpagesize())
        }
    }

    deinit {
        if hostPort != MACH_PORT_NULL {
            mach_port_deallocate(mach_task_self_, hostPort)
        }
    }

    // MARK: - Sampling

    func sample() -> SystemMetricsSnapshot {
        let cpu = sampleCPUUsagePercent()
        let mem = sampleMemoryUsage()
        let temp = sampleTemperature()
        return SystemMetricsSnapshot(
            cpuUsagePercent: cpu,
            memoryUsedBytes: mem.used,
            memoryTotalBytes: mem.total,
            memoryUsagePercent: mem.percent,
            temperatureCelsius: temp?.celsius,
            temperatureSource: temp?.source
        )
    }

    // MARK: - Formatting

    static func formatCPU(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "--%" }
        let clamped = max(0, min(100, Int(percent.rounded())))
        return "\(clamped)%"
    }

    static func formatMemory(usedBytes: UInt64, totalBytes: UInt64) -> String {
        guard totalBytes > 0 else { return "--" }
        let usedGB = Double(usedBytes) / bytesPerGiB
        let totalGB = Double(totalBytes) / bytesPerGiB
        let roundedTotal = totalGB.rounded()
        if abs(totalGB - roundedTotal) < 0.05 && roundedTotal >= 1 {
            return String(format: "%.1f/%dGB", usedGB, Int(roundedTotal))
        }
        return String(format: "%.1f/%.1fGB", usedGB, totalGB)
    }

    static func maxMemoryTemplateString(totalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        guard totalBytes > 0 else { return "99.9/99GB" }
        let totalGB = Double(totalBytes) / bytesPerGiB
        let roundedTotal = totalGB.rounded()
        if abs(totalGB - roundedTotal) < 0.05 && roundedTotal >= 1 {
            let totalInt = Int(roundedTotal)
            let maxUsedSample = max(9.9, Double(totalInt))
            return String(format: "%.1f/%dGB", maxUsedSample, totalInt)
        }
        return String(format: "%.1f/%.1fGB", max(9.9, totalGB), totalGB)
    }

    static func formatTemperature(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--°C" }
        return "\(Int(celsius.rounded()))°C"
    }

    static func formatSummary(_ snapshot: SystemMetricsSnapshot) -> String {
        let cpu = "CPU \(formatCPU(snapshot.cpuUsagePercent))"
        let mem = "内存 \(formatMemory(usedBytes: snapshot.memoryUsedBytes, totalBytes: snapshot.memoryTotalBytes))"
        let temp = formatTemperature(snapshot.temperatureCelsius)
        return "\(cpu) | \(mem) | \(temp)"
    }

    static func formatTooltip(_ snapshot: SystemMetricsSnapshot) -> String {
        let cpuText = "CPU 使用率：\(formatCPU(snapshot.cpuUsagePercent))"
        let memPct = Int(max(0, min(100, snapshot.memoryUsagePercent.rounded())))
        let memText = "内存占用：\(formatMemory(usedBytes: snapshot.memoryUsedBytes, totalBytes: snapshot.memoryTotalBytes))（\(memPct)%）"
        let tempText: String
        if let c = snapshot.temperatureCelsius, c.isFinite {
            let sourceSuffix = snapshot.temperatureSource.map { "（\($0)）" } ?? ""
            tempText = String(format: "温度：%.1f°C%@", c, sourceSuffix)
        } else {
            tempText = "温度：暂无传感器读数"
        }
        return "\(cpuText)\n\(memText)\n\(tempText)"
    }

    // MARK: - CPU (Mach HOST_CPU_LOAD_INFO)

    private func sampleCPUUsagePercent() -> Double? {
        var loadInfo = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &loadInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }

        let current = (
            user: loadInfo.cpu_ticks.0,
            system: loadInfo.cpu_ticks.1,
            idle: loadInfo.cpu_ticks.2,
            nice: loadInfo.cpu_ticks.3
        )
        defer { previousCPUTicks = current }

        guard let prev = previousCPUTicks else { return nil }
        let userDiff = UInt64(current.user &- prev.user)
        let systemDiff = UInt64(current.system &- prev.system)
        let idleDiff = UInt64(current.idle &- prev.idle)
        let niceDiff = UInt64(current.nice &- prev.nice)

        let active = userDiff + systemDiff + niceDiff
        let total = active + idleDiff
        guard total > 0 else { return 0.0 }
        return min(100.0, max(0.0, Double(active) / Double(total) * 100.0))
    }

    // MARK: - Memory (Mach HOST_VM_INFO64, matching Activity Monitor)

    private func sampleMemoryUsage() -> (used: UInt64, total: UInt64, percent: Double) {
        let total = ProcessInfo.processInfo.physicalMemory
        guard pageSizeBytes > 0 else {
            return (0, total, 0.0)
        }

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return (0, total, 0.0)
        }

        // Activity Monitor "Memory Used" = App (internal - purgeable) + Wired + Compressed
        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStats.wire_count)
        let compressedPages = UInt64(vmStats.compressor_page_count)

        let rawUsed = (appPages + wiredPages + compressedPages) * pageSizeBytes
        let used = min(total, rawUsed)
        let percent = total > 0 ? (Double(used) / Double(total) * 100.0) : 0.0
        return (used, total, min(100.0, max(0.0, percent)))
    }

    // MARK: - Temperature (AppleSMC + IOHID)

    private func sampleTemperature() -> (celsius: Double, source: String)? {
        #if arch(arm64)
        if let hid = hidReader.readTemperature(validRange: Self.validTempRange) {
            return hid
        }
        if let smc = smcReader.readTemperature(validRange: Self.validTempRange) {
            return smc
        }
        return nil
        #else
        if let smc = smcReader.readTemperature(validRange: Self.validTempRange) {
            return smc
        }
        if let hid = hidReader.readTemperature(validRange: Self.validTempRange) {
            return hid
        }
        return nil
        #endif
    }
}

// MARK: - AppleSMC Reader (Exact 80-byte C ABI)

private final class AppleSMCTemperatureReader {
    private static let smcStructSize = 80
    private static let kSMCHandleYPCEvent: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyInfo: UInt8 = 9

    // Verified C ABI byte offsets of SMCKeyData_t on macOS (x86_64 & arm64)
    private static let offsetKey = 0
    private static let offsetKeyInfoDataSize = 28
    private static let offsetKeyInfoDataType = 32
    private static let offsetResult = 40
    private static let offsetData8 = 42
    private static let offsetBytes = 48

    private struct CachedKey {
        let name: String
        let fourCC: UInt32
        let dataSize: UInt32
        let dataType: UInt32
    }

    #if arch(arm64)
    private static let candidateKeys = [
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0T", "Tp0X", "Tp0b", "Tp0f",
        "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09",
        "TC0P", "TC0D", "TC0E", "TC0F", "TCXC"
    ]
    #else
    private static let candidateKeys = [
        "TC0P", "TC0D", "TC0E", "TC0F", "TCXC", "TCSA", "TC0C", "TC1C",
        "Tp01", "Tp05", "Tp09", "Tp0T", "Te05"
    ]
    #endif

    private var connection: io_connect_t = 0
    private var openAttempted = false
    private var cachedKey: CachedKey?
    private var nextProbeRetryUptime: TimeInterval = 0
    private var smcInputBuf = [UInt8](repeating: 0, count: AppleSMCTemperatureReader.smcStructSize)
    private var smcOutputBuf = [UInt8](repeating: 0, count: AppleSMCTemperatureReader.smcStructSize)

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    func readTemperature(validRange: ClosedRange<Double>) -> (celsius: Double, source: String)? {
        guard ensureOpen() else { return nil }

        if let cached = cachedKey {
            if let value = readValue(for: cached), validRange.contains(value) {
                return (value, "SMC \(cached.name)")
            }
            // Key failed or drifted out of range; re-probe next time
            cachedKey = nil
        }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        guard nowUptime >= nextProbeRetryUptime else { return nil }

        for keyName in Self.candidateKeys {
            let keyCode = Self.fourCC(keyName)
            guard let info = queryKeyInfo(fourCC: keyCode) else { continue }
            let candidate = CachedKey(
                name: keyName,
                fourCC: keyCode,
                dataSize: info.dataSize,
                dataType: info.dataType
            )
            if let value = readValue(for: candidate), validRange.contains(value) {
                cachedKey = candidate
                nextProbeRetryUptime = 0
                return (value, "SMC \(keyName)")
            }
        }

        nextProbeRetryUptime = nowUptime + 60.0
        return nil
    }

    private func ensureOpen() -> Bool {
        if connection != 0 { return true }
        if openAttempted { return false }
        openAttempted = true

        guard let matching = IOServiceMatching("AppleSMC") else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == KERN_SUCCESS, conn != 0 else { return false }
        connection = conn
        return true
    }

    private func zeroBuffers() {
        smcInputBuf.withUnsafeMutableBytes { _ = memset($0.baseAddress, 0, Self.smcStructSize) }
        smcOutputBuf.withUnsafeMutableBytes { _ = memset($0.baseAddress, 0, Self.smcStructSize) }
    }

    private func queryKeyInfo(fourCC: UInt32) -> (dataSize: UInt32, dataType: UInt32)? {
        zeroBuffers()
        Self.writeUInt32(fourCC, to: &smcInputBuf, offset: Self.offsetKey)
        smcInputBuf[Self.offsetData8] = Self.kSMCGetKeyInfo

        guard callSMC() else { return nil }

        let dataSize = Self.readUInt32(from: smcOutputBuf, offset: Self.offsetKeyInfoDataSize)
        let dataType = Self.readUInt32(from: smcOutputBuf, offset: Self.offsetKeyInfoDataType)
        guard dataSize > 0, dataSize <= 32 else { return nil }
        return (dataSize, dataType)
    }

    private func readValue(for key: CachedKey) -> Double? {
        zeroBuffers()
        Self.writeUInt32(key.fourCC, to: &smcInputBuf, offset: Self.offsetKey)
        Self.writeUInt32(key.dataSize, to: &smcInputBuf, offset: Self.offsetKeyInfoDataSize)
        smcInputBuf[Self.offsetData8] = Self.kSMCReadKey

        guard callSMC() else { return nil }

        let typeStr = Self.fourCCString(key.dataType)
        let b0 = smcOutputBuf[Self.offsetBytes]
        let b1 = smcOutputBuf[Self.offsetBytes + 1]
        let b2 = smcOutputBuf[Self.offsetBytes + 2]
        let b3 = smcOutputBuf[Self.offsetBytes + 3]

        switch typeStr {
        case "sp78":
            guard key.dataSize >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(b0) << 8) | UInt16(b1))
            return Double(raw) / 256.0
        case "fpe2":
            guard key.dataSize >= 2 else { return nil }
            let raw = (UInt16(b0) << 8) | UInt16(b1)
            return Double(raw) / 4.0
        case "flt ":
            guard key.dataSize >= 4 else { return nil }
            let bits = UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        default:
            return nil
        }
    }

    private func callSMC() -> Bool {
        var outSize = Self.smcStructSize
        let kr: kern_return_t = smcInputBuf.withUnsafeBytes { inBuf in
            smcOutputBuf.withUnsafeMutableBytes { outBuf in
                guard let inBase = inBuf.baseAddress, let outBase = outBuf.baseAddress else {
                    return KERN_INVALID_ADDRESS
                }
                return IOConnectCallStructMethod(
                    connection,
                    Self.kSMCHandleYPCEvent,
                    inBase,
                    Self.smcStructSize,
                    outBase,
                    &outSize
                )
            }
        }
        return kr == KERN_SUCCESS && smcOutputBuf[Self.offsetResult] == 0
    }

    private static func fourCC(_ s: String) -> UInt32 {
        var value: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            value = (value << 8) | UInt32(byte)
        }
        return value
    }

    private static func fourCCString(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private static func writeUInt32(_ value: UInt32, to buffer: inout [UInt8], offset: Int) {
        var v = value
        withUnsafeBytes(of: &v) { raw in
            for i in 0..<4 {
                buffer[offset + i] = raw[i]
            }
        }
    }

    private static func readUInt32(from buffer: [UInt8], offset: Int) -> UInt32 {
        buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
    }
}

// MARK: - IOHID Thermal Sensor Reader (Primary for Apple Silicon M1/M2/M3/M4)

private final class IOHIDTemperatureReader {
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, UnsafeRawPointer?, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatValueFn = @convention(c) (CFTypeRef, UInt32) -> Double

    private static let kIOHIDEventTypeTemperature: Int64 = 15
    private static let kIOHIDEventFieldTemperatureLevel: UInt32 = 15 << 16

    private var loaded = false
    private var available = false
    private var client: CFTypeRef?

    private var fnSetMatching: SetMatchingFn?
    private var fnCopyServices: CopyServicesFn?
    private var fnCopyProperty: CopyPropertyFn?
    private var fnCopyEvent: CopyEventFn?
    private var fnGetFloatValue: GetFloatValueFn?

    private struct CachedSensor {
        let service: CFTypeRef
        let isPreferred: Bool
    }
    private var cachedSensors: [CachedSensor] = []
    private var sensorsRefreshedUptime: TimeInterval = 0
    private var nextSensorProbeUptime: TimeInterval = 0

    func readTemperature(validRange: ClosedRange<Double>) -> (celsius: Double, source: String)? {
        guard ensureInitialized(),
              let client,
              let fnCopyServices,
              let fnCopyProperty,
              let fnCopyEvent,
              let fnGetFloatValue
        else { return nil }

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let shouldProbe = (cachedSensors.isEmpty && nowUptime >= nextSensorProbeUptime)
            || (!cachedSensors.isEmpty && (nowUptime - sensorsRefreshedUptime) >= 300.0)
        if shouldProbe {
            if let servicesCF = fnCopyServices(client)?.takeRetainedValue() {
                let count = CFArrayGetCount(servicesCF)
                var next: [CachedSensor] = []
                next.reserveCapacity(count)
                for idx in 0..<count {
                    guard let rawPtr = CFArrayGetValueAtIndex(servicesCF, idx) else { continue }
                    let service = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeUnretainedValue()
                    let productName: String
                    if let prop = fnCopyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String {
                        productName = prop
                    } else {
                        productName = ""
                    }
                    let lower = productName.lowercased()
                    let isPreferred = lower.contains("tdie") || lower.contains("soc mtr") || lower.contains("pacc") ||
                        lower.contains("eacc") || lower.contains("cpu") || lower.contains("die")
                    next.append(CachedSensor(service: service, isPreferred: isPreferred))
                }
                cachedSensors = next
                sensorsRefreshedUptime = nowUptime
                if cachedSensors.isEmpty {
                    nextSensorProbeUptime = nowUptime + 60.0
                } else {
                    nextSensorProbeUptime = 0
                }
            } else {
                nextSensorProbeUptime = nowUptime + 60.0
            }
        }

        guard !cachedSensors.isEmpty else { return nil }

        var preferredSum = 0.0
        var preferredCount = 0
        var fallbackSum = 0.0
        var fallbackCount = 0

        for sensor in cachedSensors {
            guard let event = fnCopyEvent(sensor.service, Self.kIOHIDEventTypeTemperature, nil, 0)?.takeRetainedValue() else {
                continue
            }
            let temp = fnGetFloatValue(event, Self.kIOHIDEventFieldTemperatureLevel)
            guard temp.isFinite, validRange.contains(temp) else { continue }

            if sensor.isPreferred {
                preferredSum += temp
                preferredCount += 1
            } else {
                fallbackSum += temp
                fallbackCount += 1
            }
        }

        if preferredCount > 0 {
            return (preferredSum / Double(preferredCount), "SoC/CPU")
        }
        if fallbackCount > 0 {
            return (fallbackSum / Double(fallbackCount), "传感器")
        }
        // Back off for 60s before re-enumerating if cached sensors stopped returning valid readings.
        cachedSensors.removeAll(keepingCapacity: true)
        nextSensorProbeUptime = nowUptime + 60.0
        return nil
    }

    private func ensureInitialized() -> Bool {
        if loaded { return available }
        loaded = true

        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            return false
        }
        guard
            let symCreate = dlsym(handle, "IOHIDEventSystemClientCreate"),
            let symSetMatching = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
            let symCopyServices = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
            let symCopyProperty = dlsym(handle, "IOHIDServiceClientCopyProperty"),
            let symCopyEvent = dlsym(handle, "IOHIDServiceClientCopyEvent"),
            let symGetFloat = dlsym(handle, "IOHIDEventGetFloatValue")
        else {
            dlclose(handle)
            return false
        }

        let createFn = unsafeBitCast(symCreate, to: CreateClientFn.self)
        let setMatchingFn = unsafeBitCast(symSetMatching, to: SetMatchingFn.self)
        let copyServicesFn = unsafeBitCast(symCopyServices, to: CopyServicesFn.self)
        let copyPropertyFn = unsafeBitCast(symCopyProperty, to: CopyPropertyFn.self)
        let copyEventFn = unsafeBitCast(symCopyEvent, to: CopyEventFn.self)
        let getFloatFn = unsafeBitCast(symGetFloat, to: GetFloatValueFn.self)

        guard let created = createFn(kCFAllocatorDefault)?.takeRetainedValue() else {
            dlclose(handle)
            return false
        }

        let matching: [String: Any] = [
            "PrimaryUsagePage": 0xff00,
            "PrimaryUsage": 5,
        ]
        setMatchingFn(created, matching as CFDictionary)

        self.client = created
        self.fnSetMatching = setMatchingFn
        self.fnCopyServices = copyServicesFn
        self.fnCopyProperty = copyPropertyFn
        self.fnCopyEvent = copyEventFn
        self.fnGetFloatValue = getFloatFn
        self.available = true
        return true
    }
}
