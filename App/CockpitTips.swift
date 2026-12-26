import SwiftUI
import TipKit

enum CockpitTips {
    static func configure() {
        try? Tips.configure([
            .displayFrequency(.immediate),
            .datastoreLocation(.applicationDefault)
        ])
    }

    static var enabled: Bool { FirstTimeSetupStore.cockpitTipsEnabled() }
}

struct DualKnobSwitchTip: Tip {
    var title: Text { Text("Tap the knob center") }
    var message: Text? { Text("Tap to switch the inner and outer knob.") }
    var image: Image? { Image(systemName: "dial.low") }
}

struct GI275MenuTip: Tip {
    var title: Text { Text("Swipe up for the GI 275 menu") }
    var message: Text? { Text("Swipe up on the standby instrument to open the page menu.") }
    var image: Image? { Image(systemName: "chevron.up") }
}

struct SplitFullPFDTip: Tip {
    var title: Text { Text("Toggle Split and Full PFD") }
    var message: Text? { Text("Use SPLIT / FULL to switch the G500 TXi layout.") }
    var image: Image? { Image(systemName: "rectangle.split.2x1") }
}

struct HoldToTalkTip: Tip {
    var title: Text { Text("Hold to talk, release to send") }
    var message: Text? { Text("Hold the PTT control while you speak, then release to transmit.") }
    var image: Image? { Image(systemName: "mic.fill") }
}

struct ConnectFromStatusPillTip: Tip {
    @Parameter static var eligible: Bool = false

    var title: Text { Text("Connect X-Plane any time") }
    var message: Text? { Text("Tap the LIVE / BENCH / NO X-PLANE pill to open connection setup.") }
    var image: Image? { Image(systemName: "airplane") }

    var rules: [Rule] {
        #Rule(Self.$eligible) { $0 == true }
    }
}

extension View {
    @ViewBuilder
    func cockpitTip<T: Tip>(_ tip: T, arrowEdge: Edge = .bottom) -> some View {
        if CockpitTips.enabled {
            self.popoverTip(tip, arrowEdge: arrowEdge)
        } else {
            self
        }
    }
}
