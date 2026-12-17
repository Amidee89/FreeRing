import Foundation
import CoreBluetooth

public enum RingConstants {
    public static let serviceUUID = CBUUID(string: "98ed0001-a541-11e4-b6a0-0002a5d5c51b")
    public static let writeCharacteristicUUID = CBUUID(string: "98ed0002-a541-11e4-b6a0-0002a5d5c51b")
    public static let notifyCharacteristicUUID = CBUUID(string: "98ed0003-a541-11e4-b6a0-0002a5d5c51b")

    public static let deviceInformationServiceUUID = CBUUID(string: "180A")
    public static let batteryServiceUUID = CBUUID(string: "180F")
    public static let dfuServiceUUID = CBUUID(string: "FE59")
    public static let legacyDfuServiceUUID = CBUUID(string: "00001530-1212-EFDE-1523-785FEABCD123")

    public static let restoreIdentifier = "com.freering.ble.central"
    public static let maxEventsPerBatch: Int = 250
    public static let maxExtEventsPerBatch: UInt16 = 500
    public static let extGetEventTag: UInt8 = 0x2f
    public static let extGetEventSubtag: UInt8 = 0x41
    public static let extGetEventConfirmSubtag: UInt8 = 0x42
    public static let unsupportedResponseTag: UInt8 = 0x30
}
