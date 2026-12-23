import Foundation
import ProcessKit

func memoryLabel(_ bytes: UInt64) -> String {
    let mib = Double(bytes) / 1_048_576
    if mib >= 1024 { return String(format: "%.1f GB", mib / 1024) }
    if mib >= 1 { return String(format: "%.0f MB", mib) }
    return "\(bytes / 1024) KB"
}

extension Pressure {
    var title: String {
        switch self {
        case .normal: "Normal"
        case .elevated: "Elevated"
        case .critical: "Critical"
        case .unknown: "Unavailable"
        }
    }
}
