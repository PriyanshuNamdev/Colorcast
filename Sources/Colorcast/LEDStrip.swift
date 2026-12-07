import CoreBluetooth
import Foundation
import Observation
import os

/// Finds the LED strip over Bluetooth, keeps it connected, and writes colours to it.
@Observable
final class LEDStrip: NSObject {
    enum Status: Equatable {
        case bluetoothOff
        case notAllowed
        case searching
        case connecting(String)
        case connected(String)
        case unsupported(String)

        var text: String {
            switch self {
            case .bluetoothOff: "Bluetooth is off"
            case .notAllowed: "Bluetooth access is off for Colorcast"
            case .searching: "Looking for your strip"
            case .connecting(let name): "Connecting to \(name)"
            case .connected(let name): "Connected to \(name)"
            case .unsupported(let name): "\(name) isn't supported yet"
            }
        }
    }

    struct Nearby: Identifiable {
        let id: UUID
        let name: String
        let rssi: Int
        var isLikelyStrip: Bool { StripProtocol.looksLikeStrip(name) }
    }

    private(set) var status: Status = .searching
    private(set) var nearby: [Nearby] = []
    var isConnected: Bool { if case .connected = status { true } else { false } }

    /// Called when the strip is connected and ready for colours.
    @ObservationIgnored var onReady: (() -> Void)?

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var strip: CBPeripheral?
    @ObservationIgnored private var writer: (characteristic: CBCharacteristic, kind: StripProtocol)?
    @ObservationIgnored private var servicesLeft = 0
    @ObservationIgnored private var seenCharacteristics: [String] = []
    @ObservationIgnored private var lastColor: RGB8?
    @ObservationIgnored private var autoConnect = true
    /// True once the handshake and setup are done and the strip takes colours.
    @ObservationIgnored private var isReady = false
    // The MELK takes about 12 colours a second. Colours sent faster pile up in the Bluetooth
    // queue and the strip falls behind the screen (it once ran ~2 s behind). So colours go out at
    // a steady pace just under that, and every 2 seconds a confirmed write checks the queue: if it
    // comes back slowly, colours are waiting, so the pace slows; if it's quick, the pace speeds up.
    /// Time between colours.
    @ObservationIgnored private var pace = LEDStrip.fastestPace
    @ObservationIgnored private var lastWrite = ContinuousClock.now
    /// When the queue check went out, while it's on its way.
    @ObservationIgnored private var checkSentAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastCheck = ContinuousClock.now
    @ObservationIgnored private var checksLogged = 0
    /// For strips that only take confirmed writes: one is on its way.
    @ObservationIgnored private var colourWaiting = false
    /// Colours sent since launch.
    @ObservationIgnored private(set) var sentCount = 0
    private static let fastestPace = Duration.milliseconds(80)
    private static let slowestPace = Duration.milliseconds(300)

    private var savedID: UUID? {
        get { UserDefaults.standard.string(forKey: "stripID").flatMap(UUID.init) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "stripID") }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func connect(to id: UUID) {
        guard let peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        if let strip, strip != peripheral { central.cancelPeripheralConnection(strip) }
        central.stopScan()
        strip = peripheral
        writer = nil
        isReady = false
        status = .connecting(name(of: peripheral))
        central.connect(peripheral)
    }

    /// Disconnects and stops reconnecting, so another strip can be picked.
    func forget() {
        savedID = nil
        autoConnect = false
        if let strip { central.cancelPeripheralConnection(strip) }
        strip = nil
        writer = nil
        isReady = false
        scan()
    }

    /// Called every tick. Sends the newest colour once the pace allows.
    func send(_ color: RGB) {
        guard isReady, let strip, let writer else { return }
        let now = ContinuousClock.now
        checkQueue(at: now, strip, writer.characteristic, writer.kind)
        let bytes = color.bytes
        guard bytes != lastColor, now - lastWrite >= pace else { return }

        if writer.characteristic.properties.contains(.writeWithoutResponse) {
            guard strip.canSendWriteWithoutResponse else { return }
            strip.writeValue(writer.kind.color(bytes), for: writer.characteristic, type: .withoutResponse)
        } else {
            // A write that's never confirmed is given up on after a second.
            guard !colourWaiting || now - lastWrite > .seconds(1) else { return }
            strip.writeValue(writer.kind.color(bytes), for: writer.characteristic, type: .withResponse)
            colourWaiting = true
        }
        lastColor = bytes
        lastWrite = now
        sentCount += 1
    }

    /// Every 2 seconds while colours flow, sends the current colour again as a confirmed write.
    /// It queues behind any colours still waiting, so how long it takes shows the backlog.
    private func checkQueue(at now: ContinuousClock.Instant, _ strip: CBPeripheral, _ characteristic: CBCharacteristic, _ kind: StripProtocol) {
        guard characteristic.properties.isSuperset(of: [.write, .writeWithoutResponse]), let lastColor else { return }
        if let sent = checkSentAt {
            guard now - sent > .seconds(3) else { return }
            checkSentAt = nil
            adjustPace(after: now - sent)
        }
        guard now - lastCheck >= .seconds(2), now - lastWrite < .milliseconds(500) else { return }
        strip.writeValue(kind.color(lastColor), for: characteristic, type: .withResponse)
        checkSentAt = now
        lastCheck = now
    }

    private func adjustPace(after wait: Duration) {
        let waited = wait.seconds * 1000
        if wait > .milliseconds(300) {
            pace = min(pace * 1.3, Self.slowestPace)
            let ms = pace.seconds * 1000
            Logger.strip.notice("Colours waited \(waited, format: .fixed(precision: 0)) ms to reach the strip; now one every \(ms, format: .fixed(precision: 0)) ms")
        } else if wait < .milliseconds(200) {
            pace = max(pace - .milliseconds(5), Self.fastestPace)
        }
        if checksLogged < 3 {
            checksLogged += 1
            Logger.strip.notice("Colours reach the strip in \(waited, format: .fixed(precision: 0)) ms")
        }
    }

    func setPower(_ on: Bool) {
        guard isReady, let strip, let writer else { return }
        for frame in writer.kind.power(on) {
            write(frame, to: strip, writer.characteristic)
        }
        lastColor = nil
    }

    /// For one-off commands (handshake, setup, power), which must always go out.
    private func write(_ data: Data, to peripheral: CBPeripheral, _ characteristic: CBCharacteristic) {
        let type: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(data, for: characteristic, type: type)
    }

    private func scan() {
        guard central.state == .poweredOn else { return }
        status = .searching
        central.scanForPeripherals(withServices: nil)
    }

    private func name(of peripheral: CBPeripheral) -> String {
        peripheral.name ?? nearby.first { $0.id == peripheral.identifier }?.name ?? "LED strip"
    }

    private func markUnsupported(_ peripheral: CBPeripheral) {
        status = .unsupported(name(of: peripheral))
        Logger.strip.error("No known colour characteristic on \(self.name(of: peripheral), privacy: .public). Saw: \(self.seenCharacteristics.joined(separator: ", "), privacy: .public)")
    }
}

extension LEDStrip: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let id = savedID, let known = central.retrievePeripherals(withIdentifiers: [id]).first {
                peripherals[id] = known
                connect(to: id)
            } else {
                scan()
            }
        case .unauthorized:
            status = .notAllowed
        default:
            writer = nil
            isReady = false
            status = .bluetoothOff
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name, !name.isEmpty else { return }
        let id = peripheral.identifier
        if peripherals[id] == nil {
            Logger.strip.info("Found \(name, privacy: .public) (\(RSSI.intValue) dBm)")
        }
        peripherals[id] = peripheral

        let device = Nearby(id: id, name: name, rssi: RSSI.intValue)
        if let index = nearby.firstIndex(where: { $0.id == id }) {
            nearby[index] = device
        } else {
            nearby.append(device)
        }
        nearby.sort { $0.isLikelyStrip != $1.isLikelyStrip ? $0.isLikelyStrip : $0.rssi > $1.rssi }

        // Only strips close by, so a neighbour's strip isn't picked up.
        if autoConnect, strip == nil, device.isLikelyStrip, device.rssi > -75 {
            connect(to: id)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Logger.strip.info("Connected to \(self.name(of: peripheral), privacy: .public), reading its services")
        peripheral.delegate = self
        seenCharacteristics = []
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        Logger.strip.error("Couldn't connect: \(error?.localizedDescription ?? "unknown", privacy: .public)")
        guard peripheral == strip else { return }
        strip = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        guard peripheral == strip else { return }
        Logger.strip.info("Strip disconnected, waiting for it to come back")
        writer = nil
        isReady = false
        colourWaiting = false
        checkSentAt = nil
        status = .connecting(name(of: peripheral))
        central.connect(peripheral) // Doesn't time out: reconnects when the strip is back in range.
    }
}

extension LEDStrip: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        let services = peripheral.services ?? []
        servicesLeft = services.count
        guard !services.isEmpty else { return markUnsupported(peripheral) }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        servicesLeft -= 1
        for characteristic in service.characteristics ?? [] {
            seenCharacteristics.append("\(service.uuid.uuidString)/\(characteristic.uuid.uuidString)")
            guard writer == nil,
                  let kind = StripProtocol(characteristic: characteristic.uuid, deviceName: name(of: peripheral)),
                  !characteristic.properties.isDisjoint(with: [.write, .writeWithoutResponse])
            else { continue }

            writer = (characteristic, kind)
            Task { await prepare(peripheral, characteristic, kind) }
        }
        if servicesLeft == 0, writer == nil {
            markUnsupported(peripheral)
        }
    }

    /// Runs the controller's handshake and setup, then starts taking colours.
    private func prepare(_ peripheral: CBPeripheral, _ characteristic: CBCharacteristic, _ kind: StripProtocol) async {
        for frame in kind.handshake {
            write(frame, to: peripheral, characteristic)
            try? await Task.sleep(for: .seconds(1))
        }
        // The strip may have dropped or been swapped during the handshake.
        guard strip == peripheral, peripheral.state == .connected else { return }

        for command in kind.setup {
            write(command, to: peripheral, characteristic)
        }
        savedID = peripheral.identifier
        autoConnect = true
        lastColor = nil
        colourWaiting = false
        checkSentAt = nil
        pace = Self.fastestPace
        lastCheck = .now // The setup commands are still in the queue; check once they're through.
        isReady = true
        status = .connected(name(of: peripheral))
        Logger.strip.notice("Ready: \(self.name(of: peripheral), privacy: .public) speaks \(String(describing: kind), privacy: .public)")
        onReady?()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        if let sent = checkSentAt {
            checkSentAt = nil
            if error == nil { adjustPace(after: ContinuousClock.now - sent) }
            return
        }
        colourWaiting = false
    }
}
