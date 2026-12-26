import Foundation
import os

/// Messages for Console.app and `log stream`, filtered by subsystem "com.xavionics".
/// Never log keys, codes or what the pilot said.
enum Log {
    static let link = Logger(subsystem: "com.xavionics", category: "xplane")
    static let sync = Logger(subsystem: "com.xavionics", category: "panelsync")
    static let ai = Logger(subsystem: "com.xavionics", category: "atc")
    static let data = Logger(subsystem: "com.xavionics", category: "data")
}
