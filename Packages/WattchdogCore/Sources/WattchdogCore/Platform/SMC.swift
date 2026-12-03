import IOKit

/// Reads float keys from the System Management Controller through the AppleSMC user client.
/// No root needed. `PSTR` is whole-system power in watts; it refreshes about once a second,
/// where the battery gauge's accumulators refresh about once a minute.
public final class SMCReader {
    // `SMCKeyData_t` is 80 bytes: key at 0, keyInfo.dataSize at 28, keyInfo.dataType at 32,
    // result at 40, data8 (the command) at 42, bytes[32] at 48.
    private static let structSize = 80
    private static let handleYPCEvent: UInt32 = 2
    private static let readKey: UInt8 = 5
    private static let getKeyInfo: UInt8 = 9
    private static let floatType = fourCC("flt ")

    private var connection: io_connect_t = 0
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { IOServiceClose(connection) }

    /// Whole-system power (`PSTR`), or nil when the key is missing or unreadable.
    public func systemWatts() -> Double? {
        float("PSTR").map(Double.init)
    }

    public func float(_ key: String) -> Float32? {
        let code = Self.fourCC(key)
        let info: (size: UInt32, type: UInt32)
        if let cached = keyInfo[code] {
            info = cached
        } else {
            guard let output = call(key: code, command: Self.getKeyInfo, size: 0) else { return nil }
            info = (Self.load(output, 28), Self.load(output, 32))
            keyInfo[code] = info
        }
        guard info.type == Self.floatType, info.size == 4,
              let output = call(key: code, command: Self.readKey, size: info.size) else { return nil }
        let value: Float32 = Self.load(output, 48)
        return value.isFinite ? value : nil
    }

    private func call(key: UInt32, command: UInt8, size: UInt32) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        withUnsafeBytes(of: key) { input.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: size) { input.replaceSubrange(28..<32, with: $0) }
        input[42] = command
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outputSize = Self.structSize
        let result = input.withUnsafeBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                IOConnectCallStructMethod(connection, Self.handleYPCEvent, inputBytes.baseAddress, Self.structSize,
                                          outputBytes.baseAddress, &outputSize)
            }
        }
        guard result == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    private static func load<T>(_ bytes: [UInt8], _ offset: Int) -> T {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }

    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }
}
