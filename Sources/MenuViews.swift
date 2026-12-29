import AppKit

// MARK: - Menu bar icons

enum StatusIcon {
    static var bell: NSImage? { symbol("bell") }
    static var bellOff: NSImage? { symbol("bell.slash") }

    private static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Ding")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        image?.isTemplate = true
        return image
    }

    /// The blue bell shown while an alarm rings. Clicking it stops the sound.
    static var ringing: NSImage {
        let size = NSSize(width: 36, height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: "bell.and.waves.left.and.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let s = symbol.size
                symbol.draw(in: NSRect(x: (rect.width - s.width) / 2,
                                       y: (rect.height - s.height) / 2,
                                       width: s.width,
                                       height: s.height))
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Ding is ringing. Click to stop."
        return image
    }
}

// MARK: - Shared measurements, so everything in the menu lines up

enum MenuMetrics {
    static let width: CGFloat = 352      // the menu stretches rows to its full width
    static let cardInset: CGFloat = 16   // equal space on both sides; right edge meets the dividers
    static let textInset: CGFloat = 30   // same column as the menu's other text
    static let labelX: CGFloat = textInset - 2   // a text label draws its text 2 pt in from its frame
}

// MARK: - Clicks on the menu's own controls

/// Follows a click from the press until the mouse button comes up.
///
/// A menu hands the end of a click to whatever is under the pointer by then, and on macOS 27 it now and then keeps it
/// to itself. So besides `end(at:)`, for the control's mouseUp, this looks at the button too: once it has been up for
/// a moment without word of it, the click ends where the pointer was then.
final class MenuClick {
    private var onEnd: ((NSPoint) -> Void)?
    private var watch: Timer?

    /// The button went down on `view`. `onEnd` gets the point where it comes up, in the view's coordinates.
    func begin(in view: NSView, onEnd: @escaping (NSPoint) -> Void) {
        RingLog.write("trace begin")
        watch?.invalidate()
        self.onEnd = onEnd
        var cameUpAt = NSPoint.zero
        var checks = 0
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self, weak view] timer in
            guard let self, let view, let window = view.window, window.isVisible else {
                RingLog.write("trace watch-stops"); return timer.invalidate()
            }
            RingLog.write("trace look buttons \(NSEvent.pressedMouseButtons) session \(CGEventSource.buttonState(.combinedSessionState, button: .left)) hid \(CGEventSource.buttonState(.hidSystemState, button: .left)) mode \(RunLoop.current.currentMode?.rawValue ?? "none")")
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            if checks == 0 { cameUpAt = view.convert(window.mouseLocationOutsideOfEventStream, from: nil) }
            checks += 1
            if checks == 3 { self.end(at: cameUpAt) }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    func end(at point: NSPoint) {
        watch?.invalidate()
        guard let onEnd else { return }
        RingLog.write("trace end")
        self.onEnd = nil
        onEnd(point)
    }
}

// MARK: - "Next: …" line with a divider under it

final class NextHeaderView: NSView {
    private let divider = NSView()
    private let label = NSTextField(labelWithString: "")

    init(text: String) {
        let width = MenuMetrics.width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))
        autoresizingMask = [.width]

        label.lineBreakMode = .byTruncatingTail
        label.attributedStringValue = NextHeaderView.styled(text)
        label.frame = NSRect(x: MenuMetrics.labelX, y: 14,
                             width: width - MenuMetrics.labelX - MenuMetrics.cardInset, height: 17)
        label.autoresizingMask = [.width]
        addSubview(label)

        divider.wantsLayer = true
        divider.frame = NSRect(x: MenuMetrics.textInset, y: 5,
                               width: width - MenuMetrics.textInset - MenuMetrics.cardInset, height: 1)
        divider.autoresizingMask = [.width]
        addSubview(divider)
        updateDivider()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates the line while the menu is open (after an alarm is switched on or off).
    func setText(_ text: String) {
        label.attributedStringValue = NextHeaderView.styled(text)
    }

    /// "Next:" softer, the alarm and its time in the normal text colour so they stand out.
    private static func styled(_ text: String) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 13)
        let prefix = "Next: "
        guard text.hasPrefix(prefix) else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        }
        let result = NSMutableAttributedString(string: prefix, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        result.append(NSAttributedString(string: String(text.dropFirst(prefix.count)),
                                         attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        return result
    }

    private func updateDivider() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDivider()
    }
}

/// Empty space at the bottom of the list, so the last card has room around it like the sides.
final class MenuSpacerView: NSView {
    init(height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: height))
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

// MARK: - "Alarms" heading with a + button on the right, in line with the switches

final class AlarmsHeaderView: NSView {
    init(onAdd: @escaping () -> Void) {
        let width = MenuMetrics.width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        autoresizingMask = [.width]

        let label = NSTextField(labelWithString: "Alarms")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.frame = NSRect(x: MenuMetrics.labelX, y: 4, width: 200, height: 14)
        addSubview(label)

        let plus = PlusButton(action: onAdd)
        plus.setFrameOrigin(NSPoint(x: width - MenuMetrics.textInset - plus.frame.width, y: 1))
        plus.autoresizingMask = [.minXMargin]
        addSubview(plus)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

final class PlusButton: NSView {
    private let action: () -> Void
    private let click = MenuClick()
    private var trackingArea: NSTrackingArea?
    private var hovering = false {
        didSet { updateColor() }
    }

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 20))
        wantsLayer = true
        layer?.cornerRadius = 6          // a rounded rectangle, like the cards

        let icon = NSImageView(frame: bounds)
        icon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleNone
        addSubview(icon)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("New alarm")
        updateColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateColor() {
        let alpha: CGFloat = hovering ? 0.18 : 0.09
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingArea { removeTrackingArea(old) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        RingLog.write(String(format: "trace plus-down %.3f", event.timestamp))
        click.begin(in: self) { [weak self] point in
            guard let self, self.bounds.insetBy(dx: -4, dy: -4).contains(point) else { return }
            RingLog.write("trace opens")
            self.action()
        }
    }

    override func mouseUp(with event: NSEvent) {
        RingLog.write(String(format: "trace plus-up %.3f", event.timestamp))
        click.end(at: convert(event.locationInWindow, from: nil))
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

// MARK: - The alarms, one under the other

/// All the alarms in one view, so they can slide to new places while the list is open: an alarm that's switched
/// off goes to the bottom, and one that's switched on goes back up among the others.
///
/// Because rows move, the list takes the mouse for all of them: a click belongs to the row it started on.
final class AlarmListView: NSView {
    private static let slideTime: TimeInterval = 0.3
    private var rows: [AlarmRowView]        // from the top down
    private let click = MenuClick()
    private var pressed: AlarmRowView?      // the mouse button went down on this one
    private var waiting: [Alarm]?           // to show once the button is up
    private var settled: TimeInterval = 0   // when the rows are in their new places, on the clock events use

    init(rows: [AlarmRowView]) {
        self.rows = rows
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width,
                                 height: AlarmRowView.height * CGFloat(rows.count)))
        autoresizingMask = [.width]
        wantsLayer = true
        for (place, row) in rows.enumerated() {
            row.setFrameOrigin(NSPoint(x: 0, y: bottom(of: place)))
            addSubview(row)
        }
        logOrder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The bottom edge of a place in the list; place 0 is at the top.
    private func bottom(of place: Int) -> CGFloat {
        bounds.height - AlarmRowView.height * CGFloat(place + 1)
    }

    /// Shows the alarms as they are now, in this order.
    func show(_ alarms: [Alarm]) {
        guard pressed == nil else {
            waiting = alarms   // nothing moves away under a click
            return
        }
        var order: [AlarmRowView] = []
        for alarm in alarms {
            guard let row = rows.first(where: { $0.id == alarm.id }) else { continue }
            row.show(alarm)
            order.append(row)
        }
        guard order.count == rows.count, order != rows else { return }
        rows = order
        logOrder()

        settled = ProcessInfo.processInfo.systemUptime + AlarmListView.slideTime
        let distances = rows.enumerated().map { place, row in abs(row.frame.minY - bottom(of: place)) }
        let furthest = distances.max() ?? 0
        for (place, row) in rows.enumerated() where distances[place] > 0 {
            slide(row, to: bottom(of: place), inFront: distances[place] == furthest)
        }
        highlight()   // another row may be under the pointer now
    }

    /// The row that goes furthest passes in front of the others.
    private func slide(_ row: AlarmRowView, to y: CGFloat, inFront: Bool) {
        // Start from where it is on screen, which may be halfway through an earlier slide.
        let from = row.frame.minY + (row.layer?.presentation()?.transform.m42 ?? 0)
        row.setFrameOrigin(NSPoint(x: row.frame.minX, y: y))
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = row.layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = from - y
        slide.toValue = 0
        slide.duration = AlarmListView.slideTime
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(slide, forKey: "slide")
        layer.zPosition = inFront ? 1 : 0
        if inFront { row.turnSolid(for: AlarmListView.slideTime) }
    }

    // The mouse, for every row.

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { highlight() }
    override func mouseMoved(with event: NSEvent) { highlight() }
    override func mouseExited(with event: NSEvent) { highlight() }

    /// Lights up the row under the pointer.
    private func highlight() {
        guard let window else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        for row in rows { row.hovering = row.frame.contains(pointer) }
    }

    override func mouseDown(with event: NSEvent) {
        RingLog.write(String(format: "trace down %.3f", event.timestamp))
        let point = convert(event.locationInWindow, from: nil)
        click.end(at: point)   // in case the end of the click before this one is still to come
        // While the rows move, a click is meant for the alarm that was there a moment ago: it doesn't count,
        // so a quick second click can't switch another alarm.
        guard event.timestamp >= settled, let row = rows.first(where: { $0.frame.contains(point) }) else { return }
        pressed = row
        row.press(at: convert(point, to: row))
        click.begin(in: self) { [weak self] point in
            guard let self else { return }
            self.pressed = nil
            row.letGo(at: self.convert(point, to: row))
            if let alarms = self.waiting {
                self.waiting = nil
                self.show(alarms)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        RingLog.write(String(format: "trace up %.3f", event.timestamp))
        click.end(at: convert(event.locationInWindow, from: nil))
    }

    private func logOrder() {
        RingLog.write("list order | " + rows.map(\.name).joined(separator: ", "))
    }

    /// The build machine's clicks: where each alarm's switch is on screen, from the top down.
    func logSwitches() {
        guard let window else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for row in rows {
            let rect = window.convertToScreen(row.convert(row.switchFrame, to: nil))
            RingLog.write(String(format: "switch %.0f %.0f %@", rect.midX, top - rect.midY, row.name))
        }
    }
}

// MARK: - One alarm in the menu: its own bubble, with a switch on the right

final class AlarmRowView: NSView {
    static let height: CGFloat = 54
    private static let width = MenuMetrics.width
    private static let cardInset = MenuMetrics.cardInset
    private static let textInset = MenuMetrics.textInset

    let id: UUID
    var name: String { nameLabel.stringValue }
    var switchFrame: NSRect { toggle.frame }

    private let backing = NSView()   // under the bubble, only while the row passes in front of others
    private let bubble = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let toggle: MenuSwitch
    var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            updateBubble()
            RingLog.write("highlight \(hovering ? "on" : "off") \(name)")
        }
    }
    private let onToggle: (Bool) -> Void
    private let onOpen: () -> Void
    private var saving: Timer?   // the switch was just flipped, and is about to be saved

    init(alarm: Alarm, onToggle: @escaping (Bool) -> Void, onOpen: @escaping () -> Void) {
        id = alarm.id
        self.onToggle = onToggle
        self.onOpen = onOpen
        toggle = MenuSwitch(isOn: alarm.isOn)
        super.init(frame: NSRect(x: 0, y: 0, width: AlarmRowView.width, height: AlarmRowView.height))
        autoresizingMask = [.width]

        for card in [backing, bubble] {
            card.wantsLayer = true
            card.layer?.cornerRadius = 12
            card.frame = NSRect(x: AlarmRowView.cardInset,
                                y: 3,
                                width: AlarmRowView.width - AlarmRowView.cardInset * 2,
                                height: AlarmRowView.height - 6)
            card.autoresizingMask = [.width]
            addSubview(card)
        }
        backing.alphaValue = 0

        toggle.setAccessibilityLabel(alarm.displayName)
        toggle.onChange = { [weak self] on in self?.switched(on) }
        let size = MenuSwitch.size
        toggle.frame = NSRect(x: AlarmRowView.width - AlarmRowView.textInset - size.width,
                              y: (AlarmRowView.height - size.height) / 2,
                              width: size.width,
                              height: size.height)
        toggle.autoresizingMask = [.minXMargin]
        addSubview(toggle)

        let textWidth = toggle.frame.minX - 12 - MenuMetrics.labelX
        nameLabel.stringValue = alarm.displayName
        nameLabel.font = .menuFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.frame = NSRect(x: MenuMetrics.labelX, y: 28, width: textWidth, height: 17)
        nameLabel.autoresizingMask = [.width]
        addSubview(nameLabel)

        detailLabel.stringValue = Format.subtitle(alarm)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.frame = NSRect(x: MenuMetrics.labelX, y: 11, width: textWidth, height: 15)
        detailLabel.autoresizingMask = [.width]
        addSubview(detailLabel)

        updateName(on: alarm.isOn)
        updateBubble()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateName(on: Bool) {
        // An alarm that's off greys out completely, so you can tell at a glance.
        nameLabel.textColor = on ? .labelColor : .tertiaryLabelColor
        detailLabel.textColor = on ? .secondaryLabelColor : .tertiaryLabelColor
    }

    private func updateBubble() {
        let alpha: CGFloat = hovering ? 0.13 : 0.07
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.bubble.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBubble()
    }

    /// The bubbles are see-through, so while this one passes in front of others it gets a backing in about the
    /// menu's own colour. Otherwise the words of two alarms would mix.
    func turnSolid(for duration: TimeInterval) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        backing.layer?.backgroundColor = NSColor(white: dark ? 0.2 : 0.95, alpha: 1).cgColor
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.15, 0.85, 1]
        fade.duration = duration
        backing.layer?.add(fade, forKey: "solid")
    }

    private func switched(_ on: Bool) {
        RingLog.write("trace flip \(on ? "on" : "off")")
        updateName(on: on)
        // Save once the knob has settled, so nothing on the main thread interrupts the animation, and so a quick
        // second click still finds the switch in its place. Saving brings the open list up to date.
        saving?.invalidate()
        let save = onToggle   // saved even if the list closes first
        let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.saving = nil
            save(on)
        }
        RunLoop.main.add(timer, forMode: .common)
        saving = timer
    }

    /// Shows the alarm as it is now: a one-time alarm switches itself off once it has rung, and its details
    /// change when it's switched on ("One time" becomes "Today only").
    func show(_ alarm: Alarm) {
        guard saving == nil else { return }   // flipped but not saved yet: this comes again when it is
        toggle.set(alarm.isOn)
        updateName(on: alarm.isOn)
        detailLabel.stringValue = Format.subtitle(alarm)
    }

    // The list passes clicks on to the row they started on.

    private func isOnSwitch(_ point: NSPoint) -> Bool {
        toggle.frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    func press(at point: NSPoint) {
        if isOnSwitch(point) { toggle.press() }
    }

    /// The button came up at `point`. A click on the switch flips it, and a click anywhere else on the row opens
    /// the alarm.
    func letGo(at point: NSPoint) {
        if toggle.pressed {
            toggle.letGo(flip: isOnSwitch(point))
        } else if bounds.contains(point) && !isOnSwitch(point) {
            RingLog.write("trace opens")
            onOpen()
        }
    }
}

// MARK: - The menu before any alarm exists

final class EmptyStateView: NSView {
    private let circle = NSView()
    private let onNew: () -> Void

    init(onNew: @escaping () -> Void) {
        self.onNew = onNew
        let width: CGFloat = 300
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 156))
        autoresizingMask = [.width]

        circle.wantsLayer = true
        circle.layer?.cornerRadius = 22
        circle.frame = NSRect(x: (width - 44) / 2, y: 98, width: 44, height: 44)
        circle.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(circle)

        let bell = NSImageView(frame: NSRect(x: (width - 22) / 2, y: 109, width: 22, height: 22))
        bell.image = NSImage(systemSymbolName: "bell", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        bell.contentTintColor = .labelColor
        bell.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(bell)

        let title = NSTextField(labelWithString: "Set up your first alarm")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.alignment = .center
        title.frame = NSRect(x: 0, y: 62, width: width, height: 20)
        title.autoresizingMask = [.width]
        addSubview(title)

        let button = AccentButton(title: "New alarm") { [weak self] in self?.onNew() }
        button.setFrameOrigin(NSPoint(x: (width - button.frame.width) / 2, y: 16))
        button.autoresizingMask = [.minXMargin, .maxXMargin]
        addSubview(button)

        updateCircle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateCircle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.circle.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCircle()
    }
}

// MARK: - Switch for the alarm rows
// Draws itself, so "on" always shows your accent color. (A standard switch turns grey in a menu,
// because menus never become the active window.)

final class MenuSwitch: NSView {
    static let size = NSSize(width: 44, height: 22)

    private(set) var isOn: Bool
    var onChange: ((Bool) -> Void)?
    private let track = CALayer()
    private let knob = CALayer()
    private(set) var pressed = false
    private var laidOutSize = NSSize.zero

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: NSRect(origin: .zero, size: MenuSwitch.size))
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(knob)
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowColor = NSColor.black.cgColor
        knob.shadowOpacity = 0.25
        knob.shadowRadius = 1.5
        knob.shadowOffset = CGSize(width: 0, height: -0.5)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        apply(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows on or off without anyone clicking.
    func set(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        apply(animated: true)
    }

    private func knobRect() -> CGRect {
        let inset: CGFloat = 2
        let height = bounds.height - inset * 2
        let width = height + 8 + (pressed ? 5 : 0)   // a pill that stretches a little while held, like the Mac's own
        let x = isOn ? bounds.width - inset - width : inset
        return CGRect(x: x, y: inset, width: width, height: height)
    }

    private func trackColor() -> CGColor {
        var color = NSColor.clear.cgColor
        let on = isOn
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = (on ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.2)).cgColor
        }
        return color
    }

    /// Moves the knob and recolours the track, animated with a soft spring like the system switch.
    private func apply(animated: Bool) {
        let rect = knobRect()
        let newPosition = CGPoint(x: rect.midX, y: rect.midY)
        let newBounds = CGRect(origin: .zero, size: rect.size)
        let newColor = trackColor()

        // Start from wherever the knob is on screen right now, so a quick second click stays smooth.
        let oldPosition = knob.presentation()?.position ?? knob.position
        let oldBounds = knob.presentation()?.bounds ?? knob.bounds
        let oldColor = track.presentation()?.backgroundColor ?? track.backgroundColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = bounds
        track.cornerRadius = bounds.height / 2
        track.backgroundColor = newColor
        knob.bounds = newBounds
        knob.position = newPosition
        knob.cornerRadius = rect.height / 2
        CATransaction.commit()

        if animated {
            knob.add(spring("position", from: NSValue(point: oldPosition), to: NSValue(point: newPosition)), forKey: "position")
            knob.add(spring("bounds", from: NSValue(rect: oldBounds), to: NSValue(rect: newBounds)), forKey: "bounds")
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = oldColor
            fade.toValue = newColor
            fade.duration = 0.25
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            track.add(fade, forKey: "backgroundColor")
        }
        setAccessibilityValue(isOn)
    }

    private func spring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.mass = 1
        animation.stiffness = 420
        animation.damping = 32
        animation.duration = animation.settlingDuration
        return animation
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }   // only when the size really changes, never mid-animation
        laidOutSize = bounds.size
        apply(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply(animated: false)
    }

    func press() {
        pressed = true
        apply(animated: true)
    }

    func letGo(flip: Bool) {
        pressed = false
        if flip { isOn.toggle() }
        apply(animated: true)
        if flip { onChange?(isOn) }
    }

    override func accessibilityPerformPress() -> Bool {
        letGo(flip: true)
        return true
    }
}

// MARK: - Blue pill button for the empty menu

final class AccentButton: NSView {
    private let label = NSTextField(labelWithString: "")
    private let action: () -> Void
    private let click = MenuClick()
    private var pressed = false {
        didSet { updateColor() }
    }

    init(title: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        label.stringValue = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()
        let size = NSSize(width: ceil(label.frame.width) + 36, height: 28)
        setFrameSize(size)
        layer?.cornerRadius = size.height / 2
        label.frame = NSRect(x: 0,
                             y: ((size.height - label.frame.height) / 2).rounded(),
                             width: size.width,
                             height: label.frame.height)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        updateColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func updateColor() {
        let down = pressed
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.controlAccentColor
            let fill = down ? (base.blended(withFraction: 0.2, of: .black) ?? base) : base
            self.layer?.backgroundColor = fill.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        click.begin(in: self) { [weak self] point in
            guard let self else { return }
            self.pressed = false
            if self.bounds.contains(point) { self.action() }
        }
    }

    override func mouseUp(with event: NSEvent) {
        click.end(at: convert(event.locationInWindow, from: nil))
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}
