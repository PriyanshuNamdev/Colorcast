import AppKit
import Observation
import os

/// Ties the screen to the strip: smooths the screen's colour and sends it while sync is on.
@Observable
final class GlowModel {
    struct Display: Identifiable, Hashable {
        let id: CGDirectDisplayID
        let name: String
    }

    var isOn: Bool {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Key.isOn)
            isOn ? start() : stop()
        }
    }

    var brightness: Double {
        didSet { UserDefaults.standard.set(brightness, forKey: Key.brightness) }
    }

    var displayID: CGDirectDisplayID {
        didSet {
            UserDefaults.standard.set(displayID, forKey: Key.displayID)
            if isOn { start() }
        }
    }

    var syncKeyboard: Bool {
        didSet {
            UserDefaults.standard.set(syncKeyboard, forKey: Key.syncKeyboard)
            updateKeyboard()
        }
    }

    /// The colour the strip is gliding through, at full brightness.
    private(set) var color: RGB = .black
    private(set) var needsScreenAccess = false

    let strip = LEDStrip()
    let keyboard = KeyboardLight()
    @ObservationIgnored private let sampler = ScreenSampler()
    @ObservationIgnored private var work: Task<Void, Never>?

    var displays: [Display] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Display(id: number.uint32Value, name: screen.localizedName)
        }
    }

    init() {
        let saved = UserDefaults.standard
        isOn = saved.object(forKey: Key.isOn) as? Bool ?? true
        brightness = saved.object(forKey: Key.brightness) as? Double ?? 0.8
        displayID = (saved.object(forKey: Key.displayID) as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        syncKeyboard = saved.object(forKey: Key.syncKeyboard) as? Bool ?? true
        strip.onReady = { [weak self] in
            guard let self else { return }
            strip.setPower(isOn)
        }
        keyboard.onConnect = { [weak self] in self?.updateKeyboard() }
        keyboard.start()
        // Hand the keyboard its own lighting back when the app quits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard.restore() }
        }
        if isOn { start() }
    }

    func openScreenRecordingSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    /// macOS only applies a new Screen Recording permission after the app reopens.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        Task {
            _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            NSApp.terminate(nil)
        }
    }

    private func start() {
        let previous = work
        previous?.cancel()
        work = Task {
            await previous?.value
            await run()
        }
        updateKeyboard()
    }

    private func stop() {
        work?.cancel()
        work = nil
        strip.setPower(false)
        updateKeyboard()
    }

    private func updateKeyboard() {
        if isOn && syncKeyboard {
            Task { await keyboard.enterScreenSync() }
        } else {
            keyboard.restore()
        }
    }

    /// Keys stay readable: never dimmer than 30%, and a black screen gives a soft warm white.
    private func keyboardColor(_ color: RGB) -> RGB {
        let floor = 0.3
        guard color.peak < floor else { return color }
        guard color.peak > 0.01 else { return RGB(r: 1, g: 0.9, b: 0.78) * floor }
        return color * (floor / color.peak)
    }

    private func run() async {
        if !CGPreflightScreenCaptureAccess() {
            needsScreenAccess = true
            Logger.capture.notice("Screen Recording isn't allowed yet")
            _ = CGRequestScreenCaptureAccess()
            // Picks the permission up once it's given in System Settings. If macOS only applies
            // it after a relaunch, capture fails below and the menu keeps offering Reopen App.
            while !CGPreflightScreenCaptureAccess() {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
        }

        do {
            try await sampler.start(displayID: displayID)
            needsScreenAccess = false
            Logger.capture.notice("Screen capture started")
        } catch {
            Logger.capture.error("Couldn't start screen capture: \(error.localizedDescription, privacy: .public)")
            return
        }

        if !Task.isCancelled { strip.setPower(true) }
        // About 60 updates a second, timed on real elapsed time. The strip eases across scene
        // changes and glides calmly through the rest; the keyboard, which takes ~30 colours a
        // second, keeps the quicker adaptive filter. Each takes the newest colour as fast as its link allows.
        var glide = StripGlide()
        var filter = ColorFilter()
        var previous = ContinuousClock.now
        var rates = RateLog(start: previous, sampler: sampler, strip: strip, keyboard: keyboard)
        var trace = CommandLine.arguments.contains("--trace") ? Trace(start: previous) : nil
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let target = sampler.latest
            let dt = (now - previous).seconds
            previous = now
            let calm = glide.update(toward: target, after: dt)
            let quick = filter.update(toward: target, after: dt)
            if calm != color { color = calm }

            let output = color * brightness
            let sentBefore = (strip.sentCount, keyboard.sentCount)
            strip.send(output)
            let keyboardOutput = keyboardColor(quick * brightness)
            if syncKeyboard { keyboard.send(keyboardOutput) }
            rates.tick(at: now)
            trace?.record(
                at: now, frames: sampler.frameCount, target: target, output: output,
                strip: strip.sentCount != sentBefore.0, keyboard: keyboard.sentCount != sentBefore.1 ? keyboardOutput : nil
            )
            if trace?.isFull == true {
                trace?.save()
                trace = nil
            }
            try? await Task.sleep(until: now + .milliseconds(16), clock: .continuous)
        }
        await sampler.stop()
    }

    /// Debug: records 30 seconds of ticks (screen colour, smoothed output, what each light was
    /// sent) to trace.csv next to the app's build folder. Started with the --trace argument.
    private struct Trace {
        let start: ContinuousClock.Instant
        private var lines = ["ms,frames,target_r,target_g,target_b,out_r,out_g,out_b,strip_sent,kb_r,kb_g,kb_b"]
        private var elapsed = 0.0

        init(start: ContinuousClock.Instant) {
            self.start = start
            Logger.capture.notice("Trace: recording 30 seconds")
        }

        var isFull: Bool { elapsed >= 30 }

        mutating func record(at now: ContinuousClock.Instant, frames: Int, target: RGB, output: RGB, strip: Bool, keyboard: RGB?) {
            elapsed = (now - start).seconds
            let t = target.bytes
            let o = output.bytes
            let k = keyboard.map { "\($0.bytes.r),\($0.bytes.g),\($0.bytes.b)" } ?? ",,"
            lines.append("\(Int(elapsed * 1000)),\(frames),\(t.r),\(t.g),\(t.b),\(o.r),\(o.g),\(o.b),\(strip ? 1 : 0),\(k)")
        }

        func save() {
            let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appending(path: "trace.csv")
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            Logger.capture.notice("Trace: saved \(lines.count - 1) ticks to \(url.path, privacy: .public)")
        }
    }

    /// Logs screen frames, loop ticks and colours sent per second, for the first 30 seconds.
    private struct RateLog {
        var start: ContinuousClock.Instant
        let sampler: ScreenSampler
        let strip: LEDStrip
        let keyboard: KeyboardLight
        private var ticks = 0
        private var logged = 0
        private var counts = (frames: 0, strip: 0, keyboard: 0)

        init(start: ContinuousClock.Instant, sampler: ScreenSampler, strip: LEDStrip, keyboard: KeyboardLight) {
            self.start = start
            self.sampler = sampler
            self.strip = strip
            self.keyboard = keyboard
            counts = (sampler.frameCount, strip.sentCount, keyboard.sentCount)
        }

        mutating func tick(at now: ContinuousClock.Instant) {
            ticks += 1
            let elapsed = (now - start).seconds
            guard logged < 6, elapsed >= 5 else { return }
            let frames = Double(sampler.frameCount - counts.frames) / elapsed
            let stripRate = Double(strip.sentCount - counts.strip) / elapsed
            let keyboardRate = Double(keyboard.sentCount - counts.keyboard) / elapsed
            let tickRate = Double(ticks) / elapsed
            Logger.capture.notice("Per second: \(frames, format: .fixed(precision: 1)) screen frames, \(tickRate, format: .fixed(precision: 1)) ticks, \(stripRate, format: .fixed(precision: 1)) strip, \(keyboardRate, format: .fixed(precision: 1)) keyboard")
            logged += 1
            start = now
            ticks = 0
            counts = (sampler.frameCount, strip.sentCount, keyboard.sentCount)
        }
    }

    private enum Key {
        static let isOn = "isOn"
        static let brightness = "brightness"
        static let displayID = "displayID"
        static let syncKeyboard = "syncKeyboard"
    }
}
