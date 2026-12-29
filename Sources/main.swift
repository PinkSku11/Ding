import AppKit

// Before anything shows a time, so times follow the Mac's own 24-hour switch (see Settings.forgetOldSettings).
Settings.forgetOldSettings()

final class TraceApp: NSApplication {
    private static let names: [NSEvent.EventType: String] = [.leftMouseDown: "down", .leftMouseUp: "up", .leftMouseDragged: "drag",
                                                             .mouseMoved: "moved", .mouseEntered: "entered", .mouseExited: "exited"]
    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,
                            dequeue: Bool) -> NSEvent? {
        let event = super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: dequeue)
        if let event, let name = TraceApp.names[event.type] {
            RingLog.write(String(format: "trace app-%@ %.3f %@ window %d", dequeue ? "got" : "saw", event.timestamp, name, event.windowNumber))
        }
        return event
    }
    override func sendEvent(_ event: NSEvent) {
        if let name = TraceApp.names[event.type] { RingLog.write(String(format: "trace app-sends %.3f %@", event.timestamp, name)) }
        super.sendEvent(event)
    }
}

MainActor.assumeIsolated {
    let app = TraceApp.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
