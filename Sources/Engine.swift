import AppKit

/// One line per ring, written only when Ding is started with -DingRingLog <path> (the build machine's live test).
enum RingLog {
    private static let path = UserDefaults.standard.string(forKey: "DingRingLog")

    static func write(_ line: String) {
        guard let path else { return }
        let entry = "\(Date().timeIntervalSince1970) \(line)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            handle.closeFile()
        } else {
            try? entry.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

/// One alarm going off.
struct Ring {
    let alarm: Alarm
    let time: Date
    let next: Date?
    var snoozed = false
}

/// Keeps time: works out when each alarm rings next and fires it.
final class Engine: NSObject {
    static let shared = Engine()

    var onStateChange: (() -> Void)?

    private var due: [UUID: Date] = [:]
    private var snoozes: [UUID: Date] = [:]   // snoozed alarms and when each rings again
    private var napBlocker: NSObjectProtocol?
    private var sleepBlocker: NSObjectProtocol?

    /// Set for the next ring, so Ding sleeps until then. It goes by the clock on the wall, so it still comes on
    /// time after the Mac has slept.
    private let ringTimer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Ding ring timer"))
    private var ringTimerSetFor: Date?
    /// A check twice a minute besides, as a safety net: it also keeps "Keep Mac awake" up to date.
    private var heartbeat: Timer?

    private override init() {
        super.init()
    }

    func start() {
        // Stop macOS from napping the app, which would make alarms late. The Mac can still sleep.
        napBlocker = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Ding keeps time for your alarms")

        ringTimer.setEventHandler {
            // Over to the main thread, in a way that still gets through while a menu is open.
            RunLoop.main.perform(inModes: [.common]) { Engine.shared.tick() }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        ringTimer.schedule(wallDeadline: .distantFuture)
        ringTimer.activate()

        loadSnoozes()
        recompute()   // sets the ring timer too

        let heartbeat = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.tick()
        }
        heartbeat.tolerance = 5   // lets macOS fold it in with other work
        RunLoop.main.add(heartbeat, forMode: .common)
        self.heartbeat = heartbeat

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(clockChanged), name: .NSSystemClockDidChange, object: nil)
        center.addObserver(self, selector: #selector(clockChanged), name: .NSSystemTimeZoneDidChange, object: nil)
        center.addObserver(self, selector: #selector(clockChanged), name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        // The 24-hour switch in System Settings, which the times on screen follow.
        for name in ["AppleTimePreferencesChangedNotification", "AppleDatePreferencesChangedNotification"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(clockChanged),
                                                                name: NSNotification.Name(name), object: nil)
        }
        // Waking from sleep: catch up at once, as Ding did when it checked the clock every second.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func didWake() {
        tick()
    }

    /// Sets the ring timer for the next ring, of an alarm that's on or of a snooze.
    private func schedule() {
        let now = Date()
        let times = AlarmStore.shared.alarms.filter(\.isOn).compactMap { due[$0.id] } + snoozes.values
        var fire = times.min() ?? .distantFuture
        if fire <= now {
            fire = now.addingTimeInterval(1)   // due already but not handled yet: in a second, as before
        }
        guard fire != ringTimerSetFor else { return }
        ringTimerSetFor = fire
        ringTimer.schedule(wallDeadline: fire == .distantFuture ? .distantFuture : DispatchWallTime(date: fire),
                           leeway: .milliseconds(100))
    }

    /// The clock, the time zone, the region or the 24-hour switch changed: work out the times on screen and the
    /// next rings again.
    @objc private func clockChanged() {
        DispatchQueue.main.async { [weak self] in
            Format.reset()
            self?.recompute()
        }
    }

    /// Rebuilds every alarm's next ring from now.
    func recompute() {
        let now = Date()
        let previous = due
        due = [:]
        var finished: [UUID] = []
        for alarm in AlarmStore.shared.alarms where alarm.isOn {
            if let pending = previous[alarm.id], pending <= now, now.timeIntervalSince(pending) <= 60,
               Schedule.rings(alarm, at: pending) {
                // Due a moment ago, but not rung yet: another alarm was saved or switched in that same second.
                // Keep it so it still rings, unless this alarm itself was changed and no longer rings then.
                due[alarm.id] = pending
            } else if let time = Schedule.nextRing(for: alarm, after: now) {
                due[alarm.id] = time
            } else if alarm.isOneOff {
                finished.append(alarm.id)
            }
        }
        if !finished.isEmpty { AlarmStore.shared.switchOff(finished) }
        let ids = Set(AlarmStore.shared.alarms.map(\.id))
        if snoozes.keys.contains(where: { !ids.contains($0) }) {   // a snoozed alarm was deleted
            snoozes = snoozes.filter { ids.contains($0.key) }
            saveSnoozes()
        }
        schedule()
        updateKeepAwake(now)
        onStateChange?()
    }

    /// When the alarm rings next: when its snooze is up, if it's snoozed (it stays quiet until then).
    func nextRing(for id: UUID) -> Date? {
        snoozes[id] ?? due[id]
    }

    var hasSnoozes: Bool { !snoozes.isEmpty }

    /// The alarm that rings next, and when (a snoozed one included).
    func soonest() -> Ring? {
        var best: Ring?
        for alarm in AlarmStore.shared.alarms {
            let snoozed = snoozes[alarm.id]
            guard let time = snoozed ?? (alarm.isOn ? due[alarm.id] : nil) else { continue }
            if best == nil || time < best!.time {
                best = Ring(alarm: alarm, time: time, next: nil, snoozed: snoozed != nil)
            }
        }
        return best
    }

    // MARK: Snooze

    /// How long a snooze waits. The build machine's live test makes it shorter.
    private func snoozeLength(_ minutes: Int) -> TimeInterval {
        let test = UserDefaults.standard.double(forKey: "DingSnoozeSeconds")
        return test > 0 ? test : TimeInterval(minutes * 60)
    }

    /// A snooze button on the notification: stop this alarm's ring, and ring it again that many minutes from now.
    /// Until then it stays quiet. It rings even if the alarm has switched itself off since (a one-time alarm).
    func snoozeNow(_ id: UUID, minutes: Int) {
        Ringer.shared.stop(id)
        guard AlarmStore.shared.alarm(id) != nil else { return }
        let time = Date().addingTimeInterval(snoozeLength(minutes))
        snoozes[id] = time
        saveSnoozes()
        schedule()
        RingLog.write("snooze \(id.uuidString) for \(minutes) min until \(time.timeIntervalSince1970)")
        updateKeepAwake(Date())
        onStateChange?()
    }

    /// Switching an alarm off in the menu also cancels its snooze.
    func cancelSnooze(_ id: UUID) {
        guard snoozes.removeValue(forKey: id) != nil else { return }
        saveSnoozes()
        schedule()
        updateKeepAwake(Date())
        onStateChange?()
    }

    /// Snoozes are kept in Ding's settings, so quitting or restarting Ding doesn't lose them.
    private func loadSnoozes() {
        let saved = UserDefaults.standard.dictionary(forKey: "snoozes") as? [String: Double] ?? [:]
        snoozes = [:]
        for (key, time) in saved {
            if let id = UUID(uuidString: key) { snoozes[id] = Date(timeIntervalSince1970: time) }
        }
    }

    private func saveSnoozes() {
        var saved: [String: Double] = [:]
        for (id, time) in snoozes { saved[id.uuidString] = time.timeIntervalSince1970 }
        UserDefaults.standard.set(saved, forKey: "snoozes")
    }

    private func tick() {
        let now = Date()
        var rings: [Ring] = []
        var missed: [Ring] = []
        var finished: [UUID] = []
        var changed = false

        for alarm in AlarmStore.shared.alarms where alarm.isOn {
            guard var time = due[alarm.id], now >= time else { continue }
            changed = true
            if alarm.kind == .once {
                // The Mac may have slept through more than one of its rings: go by the latest.
                time = Schedule.lastRing(for: alarm, from: time, upTo: now)
            }
            let next = Schedule.nextRing(for: alarm, after: now)
            due[alarm.id] = next
            if let snoozed = snoozes[alarm.id], snoozed > now {
                // Snoozed: it stays quiet until the snooze is up, even an alarm that rings every few minutes.
                RingLog.write("quiet \(alarm.id.uuidString) due \(time.timeIntervalSince1970)")
            } else if now.timeIntervalSince(time) <= 60 {
                rings.append(Ring(alarm: alarm, time: time, next: next))
            } else {
                // More than a minute late: the Mac was asleep. An alarm set for a time says it was missed;
                // one that rings every few minutes or hours just carries on.
                RingLog.write("skipped \(alarm.id.uuidString) due \(time.timeIntervalSince1970)")
                if alarm.kind == .once { missed.append(Ring(alarm: alarm, time: time, next: next)) }
            }
            if next == nil && alarm.isOneOff {
                finished.append(alarm.id)
                RingLog.write("off \(alarm.id.uuidString)")
            }
        }

        for (id, time) in snoozes where now >= time {
            snoozes[id] = nil
            changed = true
            guard let alarm = AlarmStore.shared.alarm(id) else { continue }
            if now.timeIntervalSince(time) <= 60 {
                rings.append(Ring(alarm: alarm, time: time, next: due[id], snoozed: true))
            } else {
                RingLog.write("skipped \(id.uuidString) due \(time.timeIntervalSince1970)")
                missed.append(Ring(alarm: alarm, time: time, next: due[id], snoozed: true))
            }
            saveSnoozes()
        }

        if !finished.isEmpty { AlarmStore.shared.switchOff(finished) }
        if !rings.isEmpty { Ringer.shared.enqueue(rings) }
        for ring in missed {
            RingLog.write("missed \(ring.alarm.id.uuidString) due \(ring.time.timeIntervalSince1970)")
            Notifier.shared.postMissed(ring, now: now)
        }

        schedule()
        updateKeepAwake(now)
        if changed {
            onStateChange?()
        }
    }

    /// "Keep Mac awake for this alarm": no idle sleep while that alarm's time range is running,
    /// or in the few minutes before it rings once, or while it's snoozed.
    private func updateKeepAwake(_ now: Date) {
        let snoozedAwake = snoozes.keys.contains { AlarmStore.shared.alarm($0)?.keepAwake == true }
        let wanted = snoozedAwake
            || AlarmStore.shared.alarms.contains { $0.keepAwake && Schedule.wantsMacAwake($0, at: now) }
        if wanted, sleepBlocker == nil {
            sleepBlocker = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled,
                reason: "Ding keeps your Mac awake for your alarms")
        } else if !wanted, let token = sleepBlocker {
            ProcessInfo.processInfo.endActivity(token)
            sleepBlocker = nil
        }
    }
}

private extension DispatchWallTime {
    init(date: Date) {
        let seconds = date.timeIntervalSince1970
        let whole = seconds.rounded(.down)
        self.init(timespec: timespec(tv_sec: Int(whole), tv_nsec: Int((seconds - whole) * 1_000_000_000)))
    }
}
