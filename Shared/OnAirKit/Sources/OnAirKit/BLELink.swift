import CoreBluetooth
import CryptoKit
import Foundation

/// GATT layout shared by the Mac (peripheral) and devices (central).
public enum BLEProtocol {
    public static let serviceID = "8C0E6B1E-3D8B-4E7B-9E0B-5A7C1F2D9A01"
    /// Device → Mac: write with response. Encryption required.
    public static let rxID = "8C0E6B1E-3D8B-4E7B-9E0B-5A7C1F2D9A02"
    /// Mac → device: notify (and read, used once to trigger OS pairing). Encryption required.
    public static let txID = "8C0E6B1E-3D8B-4E7B-9E0B-5A7C1F2D9A03"

    public static var service: CBUUID { CBUUID(string: serviceID) }
    public static var rx: CBUUID { CBUUID(string: rxID) }
    public static var tx: CBUUID { CBUUID(string: txID) }

    /// Advertised name, so a device picks *its* Mac when several run OnAir nearby.
    /// Not a security boundary: the pinned Mac key still verifies every frame.
    public static func localName(macKeyId: String) -> String {
        "OnAir-\(P256.Signing.PublicKey.fingerprint(ofKeyId: macKeyId))"
    }
}

public enum BLELinkError: LocalizedError {
    case unavailable(CBManagerState)
    case disconnected
    case missingCharacteristics

    public var errorDescription: String? {
        switch self {
        case .unavailable(.poweredOff): "Bluetooth is off"
        case .unavailable(.unauthorized): "Bluetooth permission denied"
        case .unavailable: "Bluetooth isn't available on this device"
        case .disconnected: "Bluetooth connection lost"
        case .missingCharacteristics: "The Mac's Bluetooth service is not the expected version"
        }
    }
}

/// Device side of the Bluetooth LE transport (GATT central).
///
/// Link security comes from the OS: both characteristics require encryption, so the first
/// read triggers LE Secure Connections pairing and bonding. Frames on top are still signed.
///
/// All mutable state is confined to `queue`.
public final class BLELink: NSObject, DeviceLink, @unchecked Sendable {
    public var kind: LinkKind { .bluetooth }

    private let queue = DispatchQueue(label: "onair.ble.central")
    private let expectedName: String
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var subscribed = false

    private var connecting: CheckedContinuation<Void, Error>?
    private var failure: Error?

    /// Whole frames waiting to be written; chunks of one frame must never interleave with another's.
    private var outbox: [(chunks: [Data], done: CheckedContinuation<Void, Error>)] = []
    private var writing = false

    private var reassembler = BLEFraming.Reassembler()
    private var inbox: [Frame] = []
    private var receiver: CheckedContinuation<Frame, Error>?

    public init(macKeyId: String) {
        expectedName = BLEProtocol.localName(macKeyId: macKeyId)
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    /// Scans for the Mac, connects, pairs (OS prompt on first use) and subscribes.
    public func connect() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if let failure = self.failure { return continuation.resume(throwing: failure) }
                self.connecting = continuation
                self.startScanIfReady()
            }
        }
    }

    public func send(_ frame: Frame) async throws {
        let data = try frame.encoded()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.failure == nil, let peripheral = self.peripheral, self.subscribed else {
                    return continuation.resume(throwing: self.failure ?? BLELinkError.disconnected)
                }
                let mtu = peripheral.maximumWriteValueLength(for: .withResponse)
                self.outbox.append((BLEFraming.chunks(data, mtu: mtu), continuation))
                self.writeNext()
            }
        }
    }

    public func receive() async throws -> Frame {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Frame, Error>) in
            queue.async {
                if !self.inbox.isEmpty { return continuation.resume(returning: self.inbox.removeFirst()) }
                if let failure = self.failure { return continuation.resume(throwing: failure) }
                self.receiver = continuation
            }
        }
    }

    public func close() {
        queue.async { self.fail(BLELinkError.disconnected) }
    }

    // MARK: Queue-confined helpers

    private func startScanIfReady() {
        guard connecting != nil, peripheral == nil else { return }
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: [BLEProtocol.service])
        case .unknown, .resetting:
            break // wait for centralManagerDidUpdateState
        default:
            fail(BLELinkError.unavailable(central.state))
        }
    }

    private func writeNext() {
        guard !writing, let peripheral, let rx, !outbox.isEmpty else { return }
        if outbox[0].chunks.isEmpty {
            outbox.removeFirst().done.resume()
            return writeNext()
        }
        writing = true
        peripheral.writeValue(outbox[0].chunks.removeFirst(), for: rx, type: .withResponse)
    }

    /// Terminal: fails every waiter and tears the connection down. Idempotent.
    private func fail(_ error: Error) {
        guard failure == nil else { return }
        failure = error
        central.stopScan()
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        connecting?.resume(throwing: error)
        connecting = nil
        receiver?.resume(throwing: error)
        receiver = nil
        for pending in outbox { pending.done.resume(throwing: error) }
        outbox.removeAll()
    }
}

extension BLELink: CBCentralManagerDelegate, CBPeripheralDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        startScanIfReady()
    }

    public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        guard name == expectedName, self.peripheral == nil else { return }
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([BLEProtocol.service])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail(error ?? BLELinkError.disconnected)
    }

    public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        fail(error ?? BLELinkError.disconnected)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == BLEProtocol.service }) else {
            return fail(error ?? BLELinkError.missingCharacteristics)
        }
        peripheral.discoverCharacteristics([BLEProtocol.rx, BLEProtocol.tx], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        rx = service.characteristics?.first { $0.uuid == BLEProtocol.rx }
        tx = service.characteristics?.first { $0.uuid == BLEProtocol.tx }
        guard error == nil, let tx, rx != nil else { return fail(error ?? BLELinkError.missingCharacteristics) }
        // Encrypted read: makes the OS pair/bond before any frame is exchanged.
        peripheral.readValue(for: tx)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == BLEProtocol.tx else { return }
        if let error { return fail(error) }
        guard subscribed else {
            // Response to the pairing read: the link is now encrypted.
            return peripheral.setNotifyValue(true, for: characteristic)
        }
        guard let value = characteristic.value else { return }
        do {
            for data in try reassembler.append(value) {
                let frame = try Frame.decode(data)
                if let receiver {
                    self.receiver = nil
                    receiver.resume(returning: frame)
                } else {
                    inbox.append(frame)
                }
            }
        } catch {
            fail(error)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        guard characteristic.uuid == BLEProtocol.tx else { return }
        guard error == nil, characteristic.isNotifying else { return fail(error ?? BLELinkError.disconnected) }
        subscribed = true
        connecting?.resume()
        connecting = nil
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        writing = false
        if let error { return fail(error) }
        writeNext()
    }
}
