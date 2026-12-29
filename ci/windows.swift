// Temporary: what's on screen. "once": is Ding's list open? "width": the screen's width. "watch": every change, as it happens.
import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

func windows() -> [String] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).map { window in
        let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
        func number(_ key: String) -> Int { Int((bounds[key] as? NSNumber)?.doubleValue ?? 0) }
        let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
        let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        return "\(owner) layer \(layer) at \(number("X")),\(number("Y")) size \(number("Width"))x\(number("Height"))"
    }
}

switch CommandLine.arguments.dropFirst().first {
case "once":
    print(windows().contains { $0.hasPrefix("Ding layer 101 ") } ? "open" : "closed")
case "width":
    print(Int(NSScreen.screens[0].frame.width))
default:
    var last = Set<String>()
    var front = ""
    func look() {
        let time = String(format: "%.3f", Date().timeIntervalSince1970)
        let now = Set(windows())
        for window in now.subtracting(last).sorted() { print(time, "+", window) }
        for window in last.subtracting(now).sorted() { print(time, "-", window) }
        last = now
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
        if name != front { print(time, "in front:", name); front = name }
    }
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in look() }
    RunLoop.main.run()
}
