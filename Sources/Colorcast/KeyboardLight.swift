import Foundation
import IOKit.hid
import Observation
import os

/// Drives a Rongyuan-made keyboard's lighting (Kreo Swarm 65) over its Bluetooth vendor
/// channel: report 6 in both directions, each command prefixed with the 0x55 marker.
/// Uses the keyboard's own Screen Sync mode, whose colour stream isn't saved to its memory.
@Observable
final class KeyboardLight {
    enum Status: Equatable {
        case needsAccess
        case notConnected
        case connected(String)

        var text: String {
            switch self {
            case .needsAccess: "Allow Input Monitoring in System Settings"
            case .notConnected: "Not connected"
            case .connected(let name): name
            }
        }
    }

    private(set) var status: Status = .notConnected
    /// Called when the keyboard connects, including after it wakes from sleep.
    @ObservationIgnored var onConnect: (() -> Void)?

    private enum SyncState { case idle, entering, syncing }

    private static let vendorID = 0x3151
    private static let reportID: UInt8 = 0x06
    private static let commandMarker: UInt8 = 0x55
    private static let reportLength = 66 // ID + marker + 64-byte frame
    private static let screenSyncMode: UInt8 = 0x15
    private static let savedLightingKey = "keyboardOriginalLighting"

    @ObservationIgnored private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    @ObservationIgnored private var device: IOHIDDevice?
    @ObservationIgnored private let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: reportLength)
    @ObservationIgnored private var pending: (id: Int, opcode: UInt8, reply: CheckedContinuation<[UInt8]?, Never>)?
    @ObservationIgnored private var nextRequestID = 0
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var syncState = SyncState.idle
    @ObservationIgnored private var lastColor: RGB8?
    @ObservationIgnored private var lastSent = ContinuousClock.now
    /// One colour write in flight at a time, without blocking the main thread; newer colours
    /// wait for the next tick instead of queueing.
    @ObservationIgnored private let streamBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: reportLength)
    @ObservationIgnored private var isStreaming = false
    @ObservationIgnored private var timedWrites = 0
    /// Colours sent since launch.
    @ObservationIgnored private(set) var sentCount = 0

    /// Starts watching for the keyboard. Needs Input Monitoring, because macOS guards every
    /// keyboard device with it; key presses themselves are dropped unread.
    func start() {
        guard !isStarted else { return }
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            status = .needsAccess
            return
        }
        isStarted = true

        // 0xFF55 is the Bluetooth LE channel, 0xFF66 classic Bluetooth.
        let matching = [0xFF55, 0xFF66].map { page in
            [kIOHIDVendorIDKey: Self.vendorID, kIOHIDDeviceUsagePageKey: page, kIOHIDDeviceUsageKey: 0x0202] as CFDictionary
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, keyboardMatched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, keyboardRemoved, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let opened = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if opened != kIOReturnSuccess {
            Logger.keyboard.error("Couldn't open keyboards: \(String(opened, radix: 16), privacy: .public)")
        }
    }

    /// Switches the keyboard to Screen Sync, remembering its own lighting first. The keyboard
    /// saves this switch, so it's only sent when the mode isn't set already.
    func enterScreenSync() async {
        guard device != nil, syncState == .idle else { return }
        syncState = .entering
        guard let reply = await request(KeyboardCommand.frame([0x87], checksumAt: 7)), reply.count >= 8 else {
            Logger.keyboard.error("Couldn't read the keyboard's lighting")
            if syncState == .entering { syncState = .idle }
            return
        }
        guard syncState == .entering else { return } // Restored while waiting.

        let lighting = Array(reply[1...7]) // mode, speed, brightness, options, R, G, B
        if lighting[0] != Self.screenSyncMode {
            UserDefaults.standard.set(Data(lighting), forKey: Self.savedLightingKey)
            write(KeyboardCommand.frame([0x07, Self.screenSyncMode] + lighting[1...6], checksumAt: 8))
            Logger.keyboard.notice("Switched to Screen Sync (own lighting was mode \(lighting[0]))")
        }
        lastColor = nil
        syncState = .syncing
    }

    /// Streams the newest colour, up to about 30 a second, resending each second in case the
    /// keyboard expects a steady stream.
    func send(_ color: RGB) {
        guard syncState == .syncing, let device else { return }
        // The vendor app tops channels out at 250.
        let bytes = color.bytes
        let capped = RGB8(r: min(bytes.r, 250), g: min(bytes.g, 250), b: min(bytes.b, 250))
        let now = ContinuousClock.now
        let elapsed = now - lastSent
        // A write that never reports back shouldn't stall the stream.
        if isStreaming, elapsed > .seconds(1) { isStreaming = false }
        guard !isStreaming, (capped != lastColor && elapsed >= .milliseconds(30)) || elapsed >= .seconds(1) else { return }

        let frame = KeyboardCommand.frame([0x0E, capped.r, capped.g, capped.b], checksumAt: 7)
        streamBuffer.initialize(repeating: 0, count: Self.reportLength)
        streamBuffer[0] = Self.reportID
        streamBuffer[1] = Self.commandMarker
        for (index, byte) in frame.enumerated() {
            streamBuffer[2 + index] = byte
        }
        let result = IOHIDDeviceSetReportWithCallback(
            device, kIOHIDReportTypeOutput, CFIndex(Self.reportID), streamBuffer, Self.reportLength,
            1, keyboardWriteDone, Unmanaged.passUnretained(self).toOpaque()
        )
        guard result == kIOReturnSuccess else {
            Logger.keyboard.error("Colour write failed: \(String(result, radix: 16), privacy: .public)")
            return
        }
        isStreaming = true
        lastColor = capped
        lastSent = now
        sentCount += 1
    }

    fileprivate func streamWriteDone(_ result: IOReturn) {
        isStreaming = false
        if timedWrites < 5 {
            timedWrites += 1
            let ms = (ContinuousClock.now - lastSent).seconds * 1000
            Logger.keyboard.info("Colour write took \(ms, format: .fixed(precision: 1)) ms (result \(String(result, radix: 16), privacy: .public))")
        }
    }

    /// Puts back the keyboard's own lighting.
    func restore() {
        guard syncState != .idle else { return }
        syncState = .idle
        guard let saved = UserDefaults.standard.data(forKey: Self.savedLightingKey), saved.count == 7 else { return }
        write(KeyboardCommand.frame([0x07] + Array(saved), checksumAt: 8))
        Logger.keyboard.notice("Restored the keyboard's own lighting")
    }

    /// Sends a frame and waits for the reply that echoes its opcode.
    private func request(_ frame: [UInt8], timeout: Duration = .milliseconds(1500)) async -> [UInt8]? {
        guard pending == nil, let opcode = frame.first else { return nil }
        nextRequestID += 1
        let id = nextRequestID
        return await withCheckedContinuation { continuation in
            pending = (id, opcode, continuation)
            guard write(frame) else { return finish(id, with: nil) }
            Task {
                try? await Task.sleep(for: timeout)
                finish(id, with: nil)
            }
        }
    }

    @discardableResult
    private func write(_ frame: [UInt8]) -> Bool {
        guard let device else { return false }
        var report = [UInt8](repeating: 0, count: Self.reportLength)
        report[0] = Self.reportID
        report[1] = Self.commandMarker
        for (index, byte) in frame.prefix(64).enumerated() {
            report[2 + index] = byte
        }
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(Self.reportID), report, report.count)
        if result != kIOReturnSuccess {
            Logger.keyboard.error("Write failed: \(String(result, radix: 16), privacy: .public)")
        }
        return result == kIOReturnSuccess
    }

    private func finish(_ id: Int, with reply: [UInt8]?) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.reply.resume(returning: reply)
    }

    fileprivate func attach(_ device: IOHIDDevice) {
        guard self.device == nil else { return }
        self.device = device
        IOHIDDeviceRegisterInputReportCallback(device, inputBuffer, Self.reportLength, keyboardInputCallback, Unmanaged.passUnretained(self).toOpaque())
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Keyboard"
        status = .connected(name)
        Logger.keyboard.notice("Connected to \(name, privacy: .public)")
        onConnect?()
    }

    fileprivate func detach(_ device: IOHIDDevice) {
        guard device == self.device else { return }
        Logger.keyboard.notice("Keyboard disconnected")
        self.device = nil
        syncState = .idle
        isStreaming = false
        status = .notConnected
        if let pending { finish(pending.id, with: nil) }
    }

    fileprivate func received(_ raw: [UInt8]) {
        // IOKit may or may not include the report ID; normalise to [ID, marker, payload…].
        let bytes = raw.first == Self.reportID ? raw : [Self.reportID] + raw
        guard bytes.count >= 3, bytes[1] == Self.commandMarker, let pending, bytes[2] == pending.opcode else { return }
        finish(pending.id, with: Array(bytes[2...]))
    }
}

/// Command frames: opcode first, zero-padded, checksum = 0xFF − (sum of the bytes before it).
nonisolated enum KeyboardCommand {
    static func frame(_ bytes: [UInt8], checksumAt index: Int) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: index + 1)
        for (i, byte) in bytes.prefix(index).enumerated() {
            frame[i] = byte
        }
        let sum = frame[..<index].reduce(0) { $0 + Int($1) }
        frame[index] = 0xFF - UInt8(sum & 0xFF)
        return frame
    }
}

// IOKit callbacks arrive on the main run loop, where the manager is scheduled.

private nonisolated func keyboardMatched(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    let light = Unmanaged<KeyboardLight>.fromOpaque(context).takeUnretainedValue()
    nonisolated(unsafe) let device = device
    MainActor.assumeIsolated { light.attach(device) }
}

private nonisolated func keyboardRemoved(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context else { return }
    let light = Unmanaged<KeyboardLight>.fromOpaque(context).takeUnretainedValue()
    nonisolated(unsafe) let device = device
    MainActor.assumeIsolated { light.detach(device) }
}

private nonisolated func keyboardWriteDone(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    length: CFIndex
) {
    guard let context else { return }
    let light = Unmanaged<KeyboardLight>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { light.streamWriteDone(result) }
}

/// Only report 6 (the lighting channel) is passed on; key presses arrive on other reports
/// and are dropped here unread.
private nonisolated func keyboardInputCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    length: CFIndex
) {
    guard reportID == 6, let context else { return }
    let bytes = Array(UnsafeBufferPointer(start: report, count: length))
    let light = Unmanaged<KeyboardLight>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { light.received(bytes) }
}
