import AppKit
import CoreGraphics

/// Makes the keyboard's brightness keys act on the display under the pointer rather than only
/// on the main display, as BetterDisplay's Full Access method does. Catches F15 and F14, which
/// many keyboards (Keychron, Logitech) send for brightness up and down and macOS takes as
/// brightness keys, and the system brightness events other keyboards send.
///
/// Needs Accessibility access: without it macOS refuses the event tap and `start()` returns
/// false. The tap only decides and swallows; the brightness changes just after, so a slow
/// monitor never holds up the tap (macOS turns off a tap that answers too slowly).
@MainActor
final class BrightnessKeys {
    /// A brightness key went down, or is still held, with the pointer over `display`; `fine` when
    /// ⌥⇧ are held.
    var onKey: ((_ up: Bool, _ fine: Bool, _ display: CGDirectDisplayID) -> Void)?
    /// Whether DeskHub can set `display`'s brightness now. Keys for other displays go on to
    /// macOS as usual. Must be quick: it runs inside the tap.
    var canHandle: ((_ display: CGDirectDisplayID) -> Bool)?

    /// A volume key went down (or repeats). Returns whether DeskHub took it; otherwise it goes
    /// on to macOS. Must be quick.
    var onVolumeKey: ((_ key: VolumeKey, _ fine: Bool) -> Bool)?

    enum VolumeKey: Int {
        // NX_KEYTYPE_SOUND_UP, NX_KEYTYPE_SOUND_DOWN and NX_KEYTYPE_MUTE.
        case up = 0, down = 1, mute = 7
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Keys whose key-down was swallowed, so their key-up is swallowed too.
    private var heldKeys: Set<Int> = []
    /// A step is queued and not yet done: repeats meanwhile are dropped, not piled up.
    private var stepQueued = false
    /// Steps again while a key is held, until it is released.
    private var repeatTimer: Timer?
    private var repeatingKey: Int?

    var isRunning: Bool { tap != nil }

    // From IOKit's ev_keymap.h.
    private static let systemDefinedType = CGEventType(rawValue: 14)!  // NX_SYSDEFINED
    private static let auxControlButtons: Int16 = 8                     // NX_SUBTYPE_AUX_CONTROL_BUTTONS
    private static let brightnessUp = 2                                 // NX_KEYTYPE_BRIGHTNESS_UP
    private static let brightnessDown = 3                               // NX_KEYTYPE_BRIGHTNESS_DOWN
    private static let keyDown = 0xA
    private static let keyUp = 0xB
    /// Virtual key codes of F15 and F14.
    private static let f15: Int64 = 0x71
    private static let f14: Int64 = 0x6B
    /// `heldKeys` entries for F-keys, apart from the system key numbers.
    private static let keyCodeOffset = 1000

    /// Starts catching the keys; false if macOS refused (no Accessibility access).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << Self.systemDefinedType.rawValue
                | CGEventMask(1) << CGEventType.keyDown.rawValue
                | CGEventMask(1) << CGEventType.keyUp.rawValue,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let keys = Unmanaged<BrightnessKeys>.fromOpaque(info).takeUnretainedValue()
                let swallow = MainActor.assumeIsolated { keys.handle(type: type, event: event) }
                return swallow ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        heldKeys.removeAll()
        endRepeat()
    }

    /// True if the event is a brightness key, to be kept from macOS. Must return quickly.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS turns a tap off if it ever answers too slowly; turn it back on. A key-up may
            // have been missed meanwhile, so stop any repeat.
            endRepeat()
            heldKeys.removeAll()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        }
        if type == .keyDown || type == .keyUp {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            guard code == Self.f15 || code == Self.f14 else { return false }
            return press(key: Self.keyCodeOffset + Int(code), up: code == Self.f15, isDown: type == .keyDown,
                         isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                         flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)))
        }
        guard type == Self.systemDefinedType, let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == Self.auxControlButtons else { return false }
        let key = (nsEvent.data1 & 0xFFFF_0000) >> 16
        let state = (nsEvent.data1 & 0xFF00) >> 8
        if let volumeKey = VolumeKey(rawValue: key) {
            if state == Self.keyUp { return heldKeys.remove(key) != nil }
            guard state == Self.keyDown else { return false }
            let isRepeat = nsEvent.data1 & 0x1 != 0
            if isRepeat, volumeKey == .mute { return heldKeys.contains(key) }
            guard onVolumeKey?(volumeKey, Self.isFine(nsEvent.modifierFlags)) == true else { return false }
            heldKeys.insert(key)
            return true
        }
        guard key == Self.brightnessUp || key == Self.brightnessDown,
              state == Self.keyDown || state == Self.keyUp else { return false }
        return press(key: key, up: key == Self.brightnessUp, isDown: state == Self.keyDown,
                     isRepeat: nsEvent.data1 & 0x1 != 0, flags: nsEvent.modifierFlags)
    }

    /// A key going down, repeating or up. The keyboard's own repeats are swallowed and ignored:
    /// holding a key repeats here instead, at the system's key repeat delay and rate, so it
    /// works the same for every keyboard (some send no repeats for these keys).
    private func press(key: Int, up: Bool, isDown: Bool, isRepeat: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        guard isDown else {
            if key == repeatingKey { endRepeat() }
            return heldKeys.remove(key) != nil
        }
        if isRepeat { return heldKeys.contains(key) }
        guard let display = Self.displayUnderPointer(), canHandle?(display) == true else { return false }
        heldKeys.insert(key)
        step(up: up, fine: Self.isFine(flags))
        startRepeat(key: key, up: up)
        return true
    }

    /// ⌥⇧ (and no other modifier) held: fine steps.
    private static func isFine(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.option, .shift, .command, .control]) == [.option, .shift]
    }

    /// One step on the display under the pointer, just after the tap has answered.
    private func step(up: Bool, fine: Bool) {
        guard !stepQueued, let display = Self.displayUnderPointer(), canHandle?(display) == true else { return }
        stepQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.stepQueued = false
            self?.onKey?(up, fine, display)
        }
    }

    private func startRepeat(key: Int, up: Bool) {
        endRepeat()
        repeatingKey = key
        let interval = max(NSEvent.keyRepeatInterval, 0.07)
        let started = Date()
        // Room for a full sweep in fine steps, after which holding on does nothing anyway.
        let limit = NSEvent.keyRepeatDelay + interval * 70
        let timer = Timer(fire: Date().addingTimeInterval(NSEvent.keyRepeatDelay), interval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.repeatingKey == key else { return }
                // A key-up can go missing: stop anyway after a full sweep. (Asking whether the
                // key is still down doesn't work: many keyboards send another key that macOS
                // turns into F14/F15.) ⌥⇧ is read each time, so it can change mid-hold.
                if Date().timeIntervalSince(started) > limit {
                    self.endRepeat()
                    return
                }
                self.step(up: up, fine: Self.isFine(NSEvent.modifierFlags))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        repeatTimer = timer
    }

    private func endRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatingKey = nil
    }


    static func displayUnderPointer() -> CGDirectDisplayID? {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDirectDisplayID($0.uint32Value) }
    }
}

/// The system's brightness and volume pop-ups, shown on a chosen display. Drawn by macOS's own OSD helper
/// (private OSD framework); does nothing if that is unavailable.
@MainActor
enum BrightnessHUD {
    private static let showSelector =
        NSSelectorFromString("showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:")

    private static let manager: NSObject? = {
        guard Bundle(path: "/System/Library/PrivateFrameworks/OSD.framework")?.load() == true,
              let managerClass = NSClassFromString("OSDManager") as? NSObject.Type else { return nil }
        let shared = NSSelectorFromString("sharedManager")
        guard managerClass.responds(to: shared),
              let manager = managerClass.perform(shared)?.takeUnretainedValue() as? NSObject,
              manager.responds(to: showSelector) else { return nil }
        return manager
    }()

    /// The OSD framework's image numbers.
    enum Image: Int64 {
        case brightness = 1, volume = 3, muted = 4
    }

    /// Shows `value` (0...1) as the level on `display`.
    static func show(_ value: Double, on display: CGDirectDisplayID, image: Image = .brightness) {
        guard let manager else { return }
        typealias Show = @convention(c) (
            NSObject, Selector, Int64, UInt32, UInt32, UInt32, UInt32, UInt32, Bool
        ) -> Void
        let show = unsafeBitCast(manager.method(for: showSelector), to: Show.self)
        let total: UInt32 = 64
        show(manager, showSelector, image.rawValue, display, 0x1F4, 1500,
             UInt32((value * Double(total)).rounded()), total, false)
    }
}
