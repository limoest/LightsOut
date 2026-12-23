import Foundation
import os

enum AppLog {
    private static let subsystem = "app.lightsout.macos"

    static let general = Logger(subsystem: subsystem, category: "general")
    static let quark = Logger(subsystem: subsystem, category: "quark")
    static let search = Logger(subsystem: subsystem, category: "search")
    static let metadata = Logger(subsystem: subsystem, category: "metadata")
    static let player = Logger(subsystem: subsystem, category: "player")
    static let danmaku = Logger(subsystem: subsystem, category: "danmaku")
    static let subtitle = Logger(subsystem: subsystem, category: "subtitle")
}
