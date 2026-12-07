import CoreBluetooth
import Foundation

/// The byte commands a cheap Bluetooth LED controller understands, picked from the
/// characteristic it exposes for writing.
nonisolated enum StripProtocol: Sendable {
    /// ELK-BLEDOM family: duoCo Strip, Lotus Lamp X, "LED LAMP" apps.
    case elkBledom
    /// MELK: an ELK variant that ignores commands until it gets a handshake.
    case melk
    /// Triones family: Happy Lighting, LEDBlue, QHM apps.
    case triones
    /// LEDDMX family: "LED LAMP" app.
    case leddmx

    init?(characteristic: CBUUID, deviceName: String) {
        switch characteristic.uuidString {
        case "FFF3": self = deviceName.uppercased().hasPrefix("MELK") ? .melk : .elkBledom
        case "FFD9": self = .triones
        case "FFE1": self = .leddmx
        default: return nil
        }
    }

    /// Sent first, a second apart, before the controller accepts anything else.
    var handshake: [Data] {
        switch self {
        case .melk: [Data([0x7E, 0x07, 0x83]), Data([0x7E, 0x04, 0x04])]
        case .elkBledom, .triones, .leddmx: []
        }
    }

    /// Sent once the controller is ready. Pins its own brightness at 100% so the
    /// app's slider is the only dimmer.
    var setup: [Data] {
        switch self {
        case .elkBledom: [Data([0x7E, 0x00, 0x01, 0x64, 0x00, 0x00, 0x00, 0x00, 0xEF])]
        // MELK-OA10 first, then the other MELK models.
        case .melk: [Data([0x7E, 0x04, 0x01, 0x64, 0x01, 0xFF, 0xFF, 0x00, 0xEF]),
                     Data([0x7E, 0x04, 0x01, 0x64, 0xFF, 0x00, 0xFF, 0x00, 0xEF])]
        case .triones: []
        case .leddmx: [Data([0x7B, 0xFF, 0x01, 0x20, 0x64, 0x00, 0xFF, 0xFF, 0xBF])]
        }
    }

    func power(_ on: Bool) -> [Data] {
        switch self {
        case .elkBledom:
            on ? [Data([0x7E, 0x00, 0x04, 0xF0, 0x00, 0x01, 0xFF, 0x00, 0xEF])]
               : [Data([0x7E, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF])]
        case .melk:
            // MELK-OA10 first, then the other MELK models; each ignores the other's frame.
            on ? [Data([0x7E, 0x04, 0x04, 0xF0, 0x00, 0x01, 0xFF, 0x00, 0xEF]),
                  Data([0x7E, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0xEF])]
               : [Data([0x7E, 0x04, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF]),
                  Data([0x7E, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF])]
        case .triones:
            on ? [Data([0xCC, 0x23, 0x33])] : [Data([0xCC, 0x24, 0x33])]
        case .leddmx:
            // LEDDMX firmwares answer to one of two power frames and ignore the other, so send both.
            on ? [Data([0x7B, 0x00, 0x04, 0x01, 0x00, 0x00, 0xFF, 0x00, 0xBF]),
                  Data([0x7B, 0xFF, 0x04, 0x03, 0xFF, 0xFF, 0xFF, 0xFF, 0xBF])]
               : [Data([0x7B, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xBF]),
                  Data([0x7B, 0xFF, 0x04, 0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0xBF])]
        }
    }

    func color(_ c: RGB8) -> Data {
        switch self {
        case .elkBledom, .melk: Data([0x7E, 0x00, 0x05, 0x03, c.r, c.g, c.b, 0x00, 0xEF])
        case .triones: Data([0x56, c.r, c.g, c.b, 0x00, 0xF0, 0xAA])
        case .leddmx: Data([0x7B, 0xFF, 0x07, c.r, c.g, c.b, 0x00, 0xFF, 0xBF])
        }
    }

    /// Names these controllers advertise, used to list them first and connect on their own.
    static func looksLikeStrip(_ name: String) -> Bool {
        let name = name.uppercased()
        return ["ELK", "BLEDOM", "MELK", "TRIONES", "QHM", "LEDBLE", "LEDBLUE", "DUOCO", "LEDDMX", "LED-"]
            .contains { name.contains($0) }
    }
}
