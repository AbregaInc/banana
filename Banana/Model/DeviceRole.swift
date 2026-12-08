import Foundation

enum DeviceRole: Sendable {
    case phone
    case pad
    case mac

    static let current: DeviceRole = {
        #if os(macOS)
        return .mac
        #else
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine
        return model.hasPrefix("iPad") ? .pad : .phone
        #endif
    }()

    var isHub: Bool { self == .phone }

    var name: String {
        switch self {
        case .phone: "iPhone"
        case .pad: "iPad"
        case .mac: "Mac"
        }
    }
}
