import Foundation

public enum ProcessList {
    public static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    public static func path(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// `proc_name` fails for other users' processes, so fall back to the executable path.
    public static func name(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
            return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
        return path(pid: pid)?.split(separator: "/").last.map(String.init)
    }

    /// argv via `KERN_PROCARGS2`. Same-user processes only.
    public static func arguments(pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size)))
    }

    /// Layout: Int32 argc, exec path, NUL padding, then argc NUL-terminated strings.
    static func parseProcArgs(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, index < bytes.count {
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            arguments.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    /// A short name for what a process is doing: `claude`, `mc`, `myapp.cli supervisor`.
    /// Interpreters are named after their script or module; version-numbered binaries after
    /// the tool directory that holds them.
    public static func serviceName(arguments: [String], executablePath: String?) -> String {
        func lastComponent(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
        func isVersion(_ text: String) -> Bool {
            text.contains(".") && text.allSatisfy { $0.isNumber || $0 == "." }
        }

        var name = arguments.first.map(lastComponent) ?? executablePath.map(lastComponent) ?? "?"
        if name.hasPrefix("-") { name.removeFirst() } // login shells, e.g. "-zsh"
        if name.hasPrefix("com.apple.Virtualization.VirtualMachine") { return "VM" }
        if isVersion(name), let executablePath {
            let skipped: Set = ["versions", "bin", "libexec"]
            name = executablePath.split(separator: "/").map(String.init).dropLast().reversed()
                .first { !isVersion($0) && !skipped.contains($0) } ?? name
        }

        let interpreters: Set = ["node", "bun", "deno", "ruby", "perl", "java", "Python", "python"]
        guard interpreters.contains(name) || name.hasPrefix("python3") else { return truncated(name) }

        // Names are saved to snapshot.json and shown on screen, so never surface inline code
        // (`python -c '…'`, `node -e '…'`), which can carry tokens or other secrets.
        var inlineFlags: Set = ["-c", "-e", "--eval"]
        if name == "node" || name == "bun" { inlineFlags.formUnion(["-p", "--print"]) }
        if name == "perl" { inlineFlags.insert("-E") }

        // Interpreter options come before the script; a later "-m" belongs to the script
        // (pytest's marker flag, for example), so only an "-m" ahead of any script counts.
        let rest = Array(arguments.dropFirst())
        guard let scriptIndex = rest.firstIndex(where: { $0 == "-m" || inlineFlags.contains($0) || !$0.hasPrefix("-") })
        else { return name }
        if inlineFlags.contains(rest[scriptIndex]) { return "\(name) (inline)" }
        if rest[scriptIndex] == "-m" {
            guard scriptIndex + 1 < rest.count, isPlainWord(rest[scriptIndex + 1]) else { return name }
            let module = rest[scriptIndex + 1]
            if scriptIndex + 2 < rest.count, !rest[scriptIndex + 2].hasPrefix("-"), isPlainWord(rest[scriptIndex + 2]) {
                return "\(module) \(rest[scriptIndex + 2])"
            }
            return module
        }
        let script = rest[scriptIndex]
        let parts = script.split(separator: "/").map(String.init)
        guard let file = parts.last else { return name }
        let stem = file.split(separator: ".").first.map(String.init) ?? file
        let generic: Set = ["index", "main", "cli", "server", "app"]
        let scriptName = generic.contains(stem) && parts.count >= 2 ? parts.suffix(2).joined(separator: "/") : file
        // Combined flags such as `perl -le '…'` or `python3 -Bc '…'` put code where a script
        // would be; anything that doesn't look like a file name falls back to the interpreter.
        return isPlainWord(scriptName) ? scriptName : name
    }

    /// Longest service name kept; longer argv[0] values are cut.
    static let maxNameLength = 40

    /// A script, module or subcommand name: short, with no spaces, quotes or code punctuation.
    static func isPlainWord(_ text: String) -> Bool {
        let codeCharacters = Set("\"'`;()[]{}<>=:?&|$\\,!*")
        return !text.isEmpty && text.count <= maxNameLength
            && !text.contains { $0.isWhitespace || codeCharacters.contains($0) }
    }

    static func truncated(_ name: String) -> String {
        name.count > maxNameLength ? String(name.prefix(maxNameLength - 1)) + "…" : name
    }

    /// Picks a human name for a group of executables: the outermost `.app` bundle if any,
    /// otherwise the first executable's file name.
    public static func displayName(forPaths paths: [String]) -> String? {
        let bundles = paths.compactMap { path -> String? in
            guard let range = path.range(of: ".app/") else { return nil }
            return String(path[..<range.lowerBound])
        }
        if let outermost = bundles.min(by: { $0.count < $1.count }) {
            return outermost.split(separator: "/").last.map(String.init)
        }
        return paths.first?.split(separator: "/").last.map(String.init)
    }
}
