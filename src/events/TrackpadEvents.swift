import Cocoa

// TODO: underlying content scrolls if both Mission Control and App Expose use 4-finger swipes or are off in Trackpad settings. It doesn't scroll if any of them use 3-finger swipe though.
class TrackpadEvents {
    static func stopForRecovery() {
        shouldBeEnabled = false
        if let absorbTap { CFMachPortInvalidate(absorbTap) }
        if let detectTap { CFMachPortInvalidate(detectTap) }
    }

    /// Detection. LISTEN-ONLY on purpose: an active tap on `cghidEventTap` makes the WindowServer wait for
    /// our callback on EVERY gesture event before it processes anything queued behind it — including the
    /// mouse-moves that carry the cursor. Gesture events flow the whole time a finger is on the trackpad,
    /// so with one active tap here the cursor's latency was gated on this process for as long as the user
    /// was touching the trackpad. That is #5911: unusable cursor over the Dock and the menu bar (where you
    /// point slowly and deliberately), no CPU spike anywhere, and "disabling Gestures fixes it" — which the
    /// reporter confirmed. Listening costs the WindowServer nothing: it hands us a copy and moves on.
    private static var detectTap: CFMachPort!
    private static var detectTapSource: CFRunLoopSource?
    /// Absorption. This one IS active, because returning nil is the only way to keep the focused app from
    /// also acting on the gesture — but it is enabled only while absorbing is possible: the switcher is
    /// open, or enough fingers are down to trigger. Outside that, nothing in `touchEventHandler` can ever
    /// return true (verified by reading every path: absorb happens when the session is active, or on the
    /// single event that fires the trigger), so being absent from the stream changes no behaviour.
    private static var absorbTap: CFMachPort!
    private static var absorbTapSource: CFRunLoopSource?
    private static var absorbTapEnabled = false
    /// Whether the detection pass wants the current gesture swallowed. Written by `touchEventHandler` and
    /// read by `absorbTap`'s callback — both on the tap thread — and also cleared from main when the
    /// session ends (`reset`). That last one is a cross-thread write of a Bool whose only failure mode is
    /// one extra or one missing swallowed event at a session boundary, the same latitude the pre-existing
    /// `shouldBeEnabled` takes; a lock here would sit in the input hot path to buy nothing.
    private static var absorbGestures = false
    private static var shouldBeEnabled: Bool!
    /// One trigger kernel per slot in gesture mode: each slot has its own gesture, and a kernel's state is about one
    /// gesture's axis and finger count. Owned here, mutated only from the tap thread and from `reset`'s hop onto it.
    private static var triggerKernels = [Int: GestureTriggerKernel]()

    static func observe() {
        observe_()
        guard !StartupRecovery.isRecovering else { return }
        TrackpadEvents.toggle(gesturesNeeded())
        ScrollwheelEvents.observe()
    }

    /// The taps are pulled out of the event stream when nothing wants them. Either setting is enough: a user who
    /// summons the switcher with the keyboard still gets the two-finger tap they chose to leave it with.
    static func gesturesNeeded() -> Bool {
        !Preferences.gestureTriggerSlots().isEmpty || Preferences.hasAnyExitGesture()
    }

    static func toggle(_ enabled: Bool) {
        guard enabled != shouldBeEnabled else { return }
        shouldBeEnabled = enabled
        guard enabled else {
            if let detectTap, CFMachPortIsValid(detectTap) { CGEvent.tapEnable(tap: detectTap, enable: false) }
            // The absorbing tap follows the gesture, not the preference: with gestures off nothing can ever ask
            // for absorption, so leaving it out of the stream is both correct and one less active tap.
            setAbsorbTapEnabled(false)
            return
        }
        guard tapsAreValid() else {
            reconnect()
            return
        }
        CGEvent.tapEnable(tap: detectTap, enable: true)
    }

    /// macOS disables taps on sleep and on a callback timeout (#5723); put a disabled one back, and rebuild the
    /// pair when the port is invalid or gone. A tap left silently dead while `tapIsEnabled` still reports true
    /// is not visible here, so wake calls `reconnect()` instead.
    static func reEnableTapIfNeeded() {
        BackgroundWork.keyboardAndMouseAndTrackpadEventsThread?.async {
            guard shouldBeEnabled == true else { return }
            guard tapsAreValid() else {
                rebuildTaps()
                return
            }
            if CGEvent.reEnableTapIfNeeded(detectTap, wanted: true) {
                Logger.warning { "re-enabled disabled trackpad detect tap" }
            }
            if absorbTapEnabled, CGEvent.reEnableTapIfNeeded(absorbTap, wanted: true) {
                Logger.warning { "re-enabled disabled trackpad absorb tap" }
            }
        }
    }

    /// Build a fresh pair of taps. After sleep/wake macOS can leave the old registration silent while
    /// `tapIsEnabled` still reports true (#4548, #6024), so re-enabling the same port is not enough.
    static func reconnect() {
        BackgroundWork.keyboardAndMouseAndTrackpadEventsThread?.async {
            guard shouldBeEnabled == true else { return }
            rebuildTaps()
        }
    }

    /// Called from the main thread (`App.hideUi`), while the detectors it clears are otherwise only ever
    /// touched from tap callbacks on the input-events thread. Their state includes `GestureTracker`'s
    /// dictionary, and a `removeAll` racing an insert in a tap callback over-releases its buffer: the
    /// callback then dereferences freed memory and the app segfaults inside the reset. So we hop to the
    /// owning thread rather than lock the input hot path.
    static func reset() {
        BackgroundWork.keyboardAndMouseAndTrackpadEventsThread?.async {
            // The session is over, so absorbing is over. Without this the active tap would sit in the stream
            // until the next trackpad touch re-evaluated it — harmless, but it is exactly the state #5911 is
            // about, and a session that ends with no finger down is the common case (focus on release).
            setAbsorbTapEnabled(false)
            ScrollwheelEvents.toggle(false)
            NavigationSwipeDetector.reset()
            triggerKernels.removeAll()
        }
    }

    private static func observe_() {
        guard let taps = createTaps() else { StartupRecovery.failed("trackpad"); return }
        installTaps(taps, detectEnabled: false, absorbEnabled: false)
    }

    private static func createTaps() -> (absorb: CFMachPort, detect: CFMachPort)? {
        // CGEvent.tapCreate returns null if ensureAccessibilityCheckboxIsChecked() didn't pass
        // ORDER MATTERS, and it is decided by `tapCreate` order, not by when the runloop source is added
        // (measured on macOS 26.5 with two taps at the same point: the one created SECOND runs FIRST, and
        // swapping the `CFRunLoopAddSource` order changed nothing). The absorbing tap consults a verdict
        // the detecting tap writes, so detection has to run first — i.e. be created LAST. Created the
        // other way round, `absorbGestures` was always one event stale, which would leak precisely the
        // event that fires the trigger.
        let absorb = CGEvent.createInputTap(control: "trackpad",
            tap: .cghidEventTap,
            options: .defaultTap,
            eventsOfInterest: NSEvent.EventTypeMask.gesture.rawValue,
            callback: absorbEvent)
        let detect = CGEvent.createInputTap(control: "trackpad-detect",
            tap: .cghidEventTap, // we need raw data
            options: .listenOnly, // see `detectTap`: an active tap here gates the cursor on us (#5911)
            eventsOfInterest: NSEvent.EventTypeMask.gesture.rawValue,
            callback: handleEvent)
        guard let absorb, let detect else { return nil }
        return (absorb, detect)
    }

    private static func installTaps(_ taps: (absorb: CFMachPort, detect: CFMachPort),
                                    detectEnabled: Bool, absorbEnabled: Bool) {
        absorbTap = taps.absorb
        detectTap = taps.detect
        CFMachPortSetInvalidationCallBack(taps.absorb, tapInvalidated)
        CFMachPortSetInvalidationCallBack(taps.detect, tapInvalidated)
        absorbTapSource = CFMachPortCreateRunLoopSource(nil, taps.absorb, 0)
        detectTapSource = CFMachPortCreateRunLoopSource(nil, taps.detect, 0)
        if let runLoop = BackgroundWork.keyboardAndMouseAndTrackpadEventsThread.runLoop {
            CFRunLoopAddSource(runLoop, absorbTapSource, .commonModes)
            CFRunLoopAddSource(runLoop, detectTapSource, .commonModes)
        }
        CGEvent.tapEnable(tap: taps.absorb, enable: absorbEnabled)
        CGEvent.tapEnable(tap: taps.detect, enable: detectEnabled)
        absorbTapEnabled = absorbEnabled
        absorbGestures = false
    }

    private static func detachTaps() {
        if let runLoop = BackgroundWork.keyboardAndMouseAndTrackpadEventsThread?.runLoop {
            for source in [absorbTapSource, detectTapSource].compactMap({ $0 }) {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
            }
        }
        absorbTapSource = nil
        detectTapSource = nil
        let oldAbsorb = absorbTap
        let oldDetect = detectTap
        absorbTap = nil
        detectTap = nil
        absorbTapEnabled = false
        absorbGestures = false
        if let oldAbsorb { CFMachPortInvalidate(oldAbsorb) }
        if let oldDetect { CFMachPortInvalidate(oldDetect) }
    }

    private static func rebuildTaps() {
        guard shouldBeEnabled == true else { return }
        let absorbWanted = SwitcherSession.isActive
        detachTaps()
        guard let taps = createTaps() else {
            Logger.error { "could not recreate trackpad taps" }
            return
        }
        let detectEnabled = shouldBeEnabled == true
        installTaps(taps, detectEnabled: detectEnabled, absorbEnabled: detectEnabled && absorbWanted)
        if !absorbWanted {
            NavigationSwipeDetector.reset()
            triggerKernels.removeAll()
        }
        Logger.warning { "rebuilt trackpad taps" }
    }

    private static func tapsAreValid() -> Bool {
        guard let detectTap, let absorbTap else { return false }
        return CFMachPortIsValid(detectTap) && CFMachPortIsValid(absorbTap)
    }

    /// macOS can invalidate a tap's mach port outright (after sleep/wake or long uptime); an invalidated
    /// port cannot be re-enabled, so build a new pair. Our own `detachTaps` invalidates the old ports too,
    /// hence the identity check: only the pair still installed here needs replacing.
    private static let tapInvalidated: CFMachPortInvalidationCallBack = { port, _ in
        guard let port, let thread = BackgroundWork.keyboardAndMouseAndTrackpadEventsThread else { return }
        thread.async {
            guard shouldBeEnabled == true, port === detectTap || port === absorbTap else { return }
            Logger.warning { "trackpad tap invalidated; rebuilding" }
            rebuildTaps()
        }
    }

    /// Put the absorbing tap in or out of the stream. Called only at gesture boundaries (the finger count
    /// crossing the trigger threshold, the session opening or closing), never per event: `CGEvent.tapEnable`
    /// is IPC, and doing it per event would reintroduce exactly the cost this split removes.
    private static func setAbsorbTapEnabled(_ enabled: Bool) {
        guard enabled != absorbTapEnabled, let absorbTap else { return }
        absorbTapEnabled = enabled
        CGEvent.tapEnable(tap: absorbTap, enable: enabled)
        if !enabled { absorbGestures = false }
    }

    /// The active tap: it exists to swallow, so it does nothing else. `absorbGestures` is decided by the
    /// detection pass on the listen-only tap.
    private static let absorbEvent: CGEventTapCallBack = { _, type, cgEvent, _ in
        if type.rawValue == NSEvent.EventType.gesture.rawValue {
            if absorbGestures { return nil } // focused app won't receive the event
        } else if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
            // Named at INFO for the same reason as in `KeyboardEvents`: a dead gesture tap looks exactly
            // like #5137 from the outside, and nothing in the log used to say a tap had died.
            Logger.info { "absorb tap disabled \(type == .tapDisabledByTimeout ? "byTimeout" : "byUserInput") wanted:\(absorbTapEnabled)" }
            if absorbTapEnabled, let absorbTap { CGEvent.tapEnable(tap: absorbTap, enable: true) }
        }
        return Unmanaged.passUnretained(cgEvent)
    }

    /// Detection only. Its return value is ignored by the OS (the tap is listen-only); what it decides is
    /// carried by `absorbGestures`, which the active tap applies.
    private static let handleEvent: CGEventTapCallBack = { _, type, cgEvent, _ in
        if type.rawValue == NSEvent.EventType.gesture.rawValue {
            absorbGestures = touchEventHandler(cgEvent)
        } else if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
            // This is the tap that detects gestures at all: if it stays down, gestures are gone. Record the
            // cause (#5137), re-enable it, and let `tapInvalidated` rebuild if macOS discarded the port.
            Logger.info { "detect tap disabled \(type == .tapDisabledByTimeout ? "byTimeout" : "byUserInput") wanted:\(shouldBeEnabled == true)" }
            if shouldBeEnabled == true, let detectTap { CGEvent.tapEnable(tap: detectTap, enable: true) }
        }
        return Unmanaged.passUnretained(cgEvent)
    }

    private static func touchEventHandler(_ cgEvent: CGEvent) -> Bool {
        guard let nsEvent = cgEvent.toNSEvent() else {
            logFirstGesture { "gesture decode: the CGEvent did not convert to an NSEvent" }
            return false // don't absorb the touch event
        }
        // Gesture detection only applies to indirect (trackpad) touches. Drop direct touches up front
        // (touchscreen, Touch Bar): they aren't trackpad fingers and have no `normalizedPosition`, so
        // they'd break the gesture math and make the getter throw. This does NOT cover Universal
        // Control touches (those report as .indirect); `safeNormalizedPosition` guards those reads.
        let touches = nsEvent.allTouches().filter { $0.type == .indirect }
        if !didLogFirstGesture { reportFirstDecode(touches) }
        // macOS often sends faulty events with no touches between valid events; we ignore these as they would break our gesture logic
        guard touches.count > 0 else  { return false }
        let touchesDown = touches.filter { $0.phase == .began || $0.phase == .moved || $0.phase == .stationary }
        let fingersDown = touchesDown.count
        let gestureSlots = Preferences.gestureTriggerSlots()
        // Arm the absorbing tap only once absorbing is possible at all. The trigger needs its `requiredFingers`
        // down AND `minSwipeDistance` travelled after that, so arming on the finger count lands many
        // events before the one that has to be swallowed. One- and two-finger use — pointing, scrolling,
        // the whole of #5911 — never puts an active tap in the HID stream.
        // With no trigger configured the taps are only here for the exit gesture, which needs the session open:
        // arming on the finger count would swallow every four-finger system gesture for nothing.
        let triggerArmed = gestureSlots.contains { fingersDown >= $0.gesture.fingerCount }
        setAbsorbTapEnabled(SwitcherSession.isActive || triggerArmed)
        let touchesDownIds = Set(touchesDown.map { identity($0) })
        // isResting seems to always return false. It's not doing its job to detect resting thumb/palm/finger
        // on macOS, the finger contact surface is not exposed in NSTouch, so we can't detect big contact == palm, for example
        // the closest thing we can do to detect resting inputs is remove touches which have .phase == .stationary
        //
        // Skipped for a lone finger with the switcher closed: that is pointer mode, where the kernel only
        // needs to hear the gesture is over, and reading positions would put an exception-guarded
        // `normalizedPosition` read per touch per event into the plain-pointing hot path (#5911).
        let activeTouches = SwitcherSession.isActive || fingersDown > 1
            ? touches.filter { !$0.isResting && ($0.phase == .began || $0.phase == .moved) }.map { gestureTouch($0) }
            : []
        if SwitcherSession.isActive {
            handleEventIfAppIsBeingUsed(fingersDown, activeTouches, touchesDownIds)
            return true // absorb the touch event
        }
        // Nothing is configured to summon: the taps stay for the exit gesture alone.
        for (index, gesture) in gestureSlots {
            let kernel = triggerKernels[index] ?? GestureTriggerKernel()
            triggerKernels[index] = kernel
            let frame = GestureTriggerKernel.Frame(
                fingersDown: fingersDown, activeTouches: activeTouches, touchesDownIds: touchesDownIds,
                requiredFingers: gesture.fingerCount, swipe: swipe(gesture))
            guard kernel.handle(frame) == .trigger else { continue }
            DispatchQueue.main.async {
                ScrollwheelEvents.toggle(true)
                performHapticFeedback()
                App.showUiOrCycleSelection(index, false)
            }
            return true // absorb the touch event, so the focused app doesn't also act on it
        }
        return false
    }

    /// Feeds a synthetic vertical swipe through the kernel with the configured gesture, for the `--qa-swipe`
    /// diagnostic: the preference, its axis, its direction and its finger count are the production ones. Only the
    /// touches are made up, which is the one thing a headless check cannot produce.
    static func qaSwipe(_ dy: CGFloat) -> (preference: GesturePreference, fingers: Int, triggered: Bool) {
        let preference = Preferences.gestureTriggerSlots().first?.gesture ?? .disabled
        let count = preference.fingerCount
        // Nothing listens while the gesture is off: the taps are pulled out of the event stream entirely.
        guard preference != .disabled else { return (preference, count, false) }
        let ids = (0..<count).map { "qa\($0)" }
        let down = Set(ids)
        let began = ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5, y: 0.5), isBegan: true) }
        let moved = ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5, y: 0.5 + dy), isBegan: false) }
        let kernel = GestureTriggerKernel()
        func frame(_ touches: [GestureTouch]) -> GestureTriggerKernel.Frame {
            GestureTriggerKernel.Frame(fingersDown: count, activeTouches: touches, touchesDownIds: down,
                requiredFingers: count, swipe: swipe(preference))
        }
        _ = kernel.handle(frame(began))
        return (preference, count, kernel.handle(frame(moved)) == .trigger)
    }

    /// Which swipe the configured gesture is: the axis, and for the four-finger vertical cases that name one, the
    /// direction the fingers have to travel. `NSTouch.normalizedPosition.y` grows towards the top of the trackpad.
    private static func swipe(_ preference: GesturePreference) -> GestureTriggerKernel.Swipe {
        switch preference {
            case .threeFingerHorizontalSwipe, .fourFingerHorizontalSwipe: return .horizontal
            case .fourFingerSwipeUp: return .up
            case .fourFingerSwipeDown: return .down
            default: return .vertical
        }
    }

    /// **One line per launch on the first gesture that reaches the decoder**, so a run's log says whether
    /// this macOS still hands us what the gesture math needs: an `NSEvent` out of the tap's `CGEvent`, its
    /// trackpad touches, and a readable `normalizedPosition` on each. Every one of those is a private
    /// bridge Apple rewrites freely, and a break in any of them is silent (the swipe simply never triggers).
    /// Logged from the tap thread; both counters are only ever touched there.
    private static var didLogFirstGesture = false
    /// An empty event is normal between valid ones, so a swipe that decodes is always reported from a real
    /// touch. **A run of them is the break itself** — events arriving with nothing in them is what a rewritten
    /// bridge looks like from here — and it has to be told apart from a trackpad nobody touched, which
    /// produces no event at all. So a report is forced once this many have arrived with no touch.
    private static let emptyTouchEventsBeforeReporting = 20
    private static var emptyTouchEvents = 0

    private static func reportFirstDecode(_ touches: Set<NSTouch>) {
        if touches.isEmpty {
            emptyTouchEvents += 1
            guard emptyTouchEvents >= emptyTouchEventsBeforeReporting else { return }
        }
        logFirstGesture { describeDecodedGesture(touches) }
    }

    private static func logFirstGesture(_ line: () -> String) {
        guard !didLogFirstGesture else { return }
        didLogFirstGesture = true
        let text = line()
        Logger.info { text }
    }

    /// The touch count comes first in the line either way, so a reader can judge it without parsing prose.
    private static func describeDecodedGesture(_ touches: Set<NSTouch>) -> String {
        guard !touches.isEmpty else { return "gesture decode: 0 touches on \(emptyTouchEvents) events" }
        let readable = touches.filter { safeNormalizedPosition($0) != nil }.count
        let position = readable == touches.count ? "position ok" : "position unavailable on \(touches.count - readable)"
        return "gesture decode: \(touches.count) touches, \(position)"
    }

    /// `NSTouch.identity` is an opaque object; its description is all we need, since `GestureTracker`
    /// only ever compares identities of touches that are down at the same moment.
    private static func identity(_ touch: NSTouch) -> String {
        "\(touch.identity)"
    }

    private static func gestureTouch(_ touch: NSTouch) -> GestureTouch {
        GestureTouch(id: identity(touch), position: safeNormalizedPosition(touch), isBegan: touch.phase == .began)
    }

    /// `normalizedPosition` is the only API for an indirect touch's position, but its getter throws
    /// NSInternalInconsistencyException for some valid indirect touches (notably ones Universal Control
    /// forwards from another Mac's trackpad). Swift can't catch NSException, so read it through
    /// ObjCExceptionCatcher and treat a throw as "position unavailable"; the kernel then skips that
    /// touch, so the gesture simply doesn't trigger over Universal Control instead of crashing (#5499).
    private static var didWarnUnreadableTouch = false
    private static func safeNormalizedPosition(_ touch: NSTouch) -> NSPoint? {
        var position: NSPoint?
        ObjCExceptionCatcher.attempt { position = touch.normalizedPosition }
        if position == nil, !didWarnUnreadableTouch {
            didWarnUnreadableTouch = true
            Logger.debug { "NSTouch.normalizedPosition unavailable for some touches (e.g. Universal Control); ignoring them for gestures" }
        }
        return position
    }

    private static func handleEventIfAppIsBeingUsed(_ fingersDown: Int, _ activeTouches: [GestureTouch], _ touchesDownIds: Set<String>) {
        // Before the release branch below, which returns: a two-finger tap is decided on the frame that lifts the
        // fingers, so the detector has to hear about that frame.
        NavigationSwipeDetector.hasDetected(activeTouches, touchesDownIds, fingersDown: fingersDown)
        // Only a gesture-triggered session ends with the fingers: lifting them is the release. A shortcut-triggered
        // session ignores the trackpad's finger count, which tells it nothing.
        if let session = SwitcherSession.current, Preferences.triggerSource(session.shortcutIndex) == .gesture,
           let kernel = triggerKernels[session.shortcutIndex] {
            let requiredFingers = Preferences.gestureTrigger(session.shortcutIndex).fingerCount
            if fingersDown <= kernel.maxFingersDownDuringTrigger - requiredFingers {
                if !session.forceDoNothingOnRelease,
                   Preferences.effectiveShortcutStyle(session.shortcutIndex) == .focusOnRelease {
                    DispatchQueue.main.async {
                        App.focusTarget()
                    }
                }
                return
            }
        }
        guard activeTouches.count > 1 else { return }
        ScrollwheelEvents.toggle(true)
        let session = SwitcherSession.current
        DispatchQueue.main.async { [weak session] in
            guard let session, SwitcherSession.current === session else { return }
            CursorEvents.resetDeadzone()
        }
    }
}

/// Reads the fingers while the switcher is open, and leaves it when they ask to. Reset on every `hideUi`, so it never
/// accumulates state across sessions the way the trigger could (#5137).
class NavigationSwipeDetector {
    private static let tracker = SwitcherSwipeTracker()

    static func hasDetected(_ activeTouches: [GestureTouch], _ touchesDownIds: Set<String>, fingersDown: Int) {
        let index = SwitcherSession.current?.shortcutIndex ?? 0
        guard tracker.shouldDismiss(activeTouches: activeTouches, touchesDownIds: touchesDownIds,
            fingersDown: fingersDown, gesture: Preferences.exitGesture(index),
            now: ProcessInfo.processInfo.systemUptime) else { return }
        // Leaving without focusing: the same end state as the cancel shortcut, reached with the trackpad.
        DispatchQueue.main.async {
            performHapticFeedback()
            App.hideUi()
        }
    }

    static func reset() {
        tracker.reset()
    }

    /// Runs a whole finger-down session through a fresh tracker and reports what each step would do, performing
    /// nothing (`--qa-swipe-session`). The one-dismiss-per-session rule and the re-arm on lifting cannot be seen from a
    /// single swipe, and they are the part a headless check can still pin down.
    static func qaSwipeSession(_ travel: NSPoint, fingers: Int) -> [String] {
        let tracker = SwitcherSwipeTracker()
        let gesture = Preferences.exitGesture(0)
        let ids = (0..<fingers).map { "qa-session\($0)" }
        let down = Set(ids)
        var now = 0.0
        func report(_ dismissed: Bool) -> String { dismissed ? "dismiss" : "none" }
        func frame(_ offset: NSPoint, _ isBegan: Bool) -> [GestureTouch] {
            ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5 + offset.x, y: 0.5 + offset.y), isBegan: isBegan) }
        }
        func step(_ touches: [GestureTouch], _ fingersDown: Int, _ ids: Set<String>) -> String {
            now += 1.0 / 120
            return report(tracker.shouldDismiss(activeTouches: touches, touchesDownIds: ids,
                fingersDown: fingersDown, gesture: gesture, now: now))
        }
        var steps = [String]()
        for session in 1...2 {
            steps.append("land\(session):" + step(frame(.zero, true), fingers, down))
            steps.append("swipe\(session):" + step(frame(travel, false), fingers, down))
            // Further travel within the same stroke: a dismissal must already be spent.
            steps.append("further:" + step(frame(NSPoint(x: travel.x * 2, y: travel.y * 2), false), fingers, down))
            // Lifting the fingers ends the session and arms the next swipe.
            steps.append("lift:" + step([], 0, []))
        }
        return steps
    }

    /// Runs a two-finger tap through a fresh tracker for `--qa-tap`, performing nothing. `travel` is how far the fingers
    /// moved while down, `durationMs` how long they stayed; both are what a real tap has to stay inside.
    static func qaTap(travel: NSPoint, durationMs: Double) -> [String] {
        let tracker = SwitcherSwipeTracker()
        let ids = ["qa-tap0", "qa-tap1"]
        let down = Set(ids)
        func frame(_ offset: NSPoint, _ isBegan: Bool) -> [GestureTouch] {
            ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5 + offset.x, y: 0.5 + offset.y), isBegan: isBegan) }
        }
        let gesture = Preferences.exitGesture(0)
        let dismissed = tracker.shouldDismiss(activeTouches: frame(.zero, true), touchesDownIds: down, fingersDown: 2,
                                              gesture: gesture, now: 0)
        let moved = tracker.shouldDismiss(activeTouches: frame(travel, false), touchesDownIds: down, fingersDown: 2,
                                          gesture: gesture, now: durationMs / 1000)
        let lifted = tracker.shouldDismiss(activeTouches: [], touchesDownIds: [], fingersDown: 0,
                                           gesture: gesture, now: durationMs / 1000)
        return ["land:\(dismissed)", "move:\(moved)", "lift:\(lifted)"]
    }

    /// Performs a synthetic swipe through the detector for `--qa-swipe-active`: the tracking, the decision and the action
    /// are the production ones, and only the touches are made up. The action is dispatched like a real one, so it runs
    /// after the reply. Separate from `qaSwipeSession` because this one really acts.
    static func qaSwipe(_ travel: NSPoint, fingers: Int) {
        let ids = (0..<fingers).map { "qa-active\($0)" }
        let down = Set(ids)
        let began = ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5, y: 0.5), isBegan: true) }
        let moved = ids.map { GestureTouch(id: $0, position: NSPoint(x: 0.5 + travel.x, y: 0.5 + travel.y), isBegan: false) }
        hasDetected(began, down, fingersDown: fingers)
        hasDetected(moved, down, fingersDown: fingers)
        // Lifting the fingers is what arms another swipe, exactly as in the hand.
        hasDetected([], [], fingersDown: 0)
    }
}

fileprivate func performHapticFeedback() {
    if Preferences.trackpadHapticFeedbackEnabled {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
    }
}
