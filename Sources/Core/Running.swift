import Darwin
import Foundation

enum Running {
    static func tools() -> Set<Tool> {
        var result = Set<Tool>()
        var pids = [pid_t](repeating: 0, count: 32768)
        let capacity = Int32(pids.count * MemoryLayout<pid_t>.size)
        let count = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, capacity)
        if count <= 0 || count >= capacity { return Set(Tool.allCases) }
        for pid in pids.prefix(Int(count) / MemoryLayout<pid_t>.size) where pid > 0 {
            var name = [CChar](repeating: 0, count: 128)
            guard proc_name(pid, &name, 128) > 0 else { continue }
            let n = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.lowercased()
            switch n {
            case "xcode", "xcodebuild", "xcodebuildmcp": result.insert(.xcode)
            case "simulator": result.insert(.simulator)
            case "studio", "android studio": result.insert(.studio)
            case "gradle", "gradledaemon", "gradlewrappermain": result.insert(.gradle)
            case "java": result.insert(.java)
            case "emulator": result.insert(.emulator)
            case "idea", "pycharm", "webstorm", "phpstorm", "rider", "clion", "goland", "rustrover", "datagrip", "rubymine":
                result.insert(.editor)
            case "npm", "pnpm", "yarn", "metro", "react-native": result.insert(.node)
            case "cargo", "rustc": result.insert(.cargo)
            case "dart", "flutter": result.insert(.dart)
            case "go": result.insert(.go)
            case "pod": result.insert(.pods)
            case "pip", "pip3", "uv": result.insert(.python)
            case "brew": result.insert(.brew)
            case "mvn": result.insert(.maven)
            case "swift", "swift-build", "swift-package": result.insert(.swift)
            case "bun": result.insert(.bun)
            default: if n.hasPrefix("qemu-system") { result.insert(.emulator) }
            }
        }
        return result
    }
}
