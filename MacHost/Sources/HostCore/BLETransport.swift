import CoreBluetooth
import Foundation
import Observation
import WatchClawKit

/// Mac side of the Bluetooth LE link (GATT peripheral). Session logic lives in `SessionRouter`;
/// this adapter reassembles written chunks into Frames and notifies Frames back in chunks.
///
/// Both characteristics require encryption, so the OS pairs and bonds the devices (LE Secure
/// Connections) before any frame flows. A peripheral can't disconnect a central, so a closed
/// channel is simply ignored until the device unsubscribes.
@MainActor @Observable
public final class BLETransport: NSObject {
    /// Shown in the menu bar: why Bluetooth isn't serving, if it isn't.
    public private(set) var problem: String?

    fileprivate final class Channel: FrameChannel {
        let kind = LinkKind.bluetooth
        let central: CBCentral
        weak var transport: BLETransport?
        var session: SessionRouter.Session?
        var reassembler = BLEFraming.Reassembler()
        var isClosed = false
        /// Frames are handled strictly in order (a `register` may wait on the user's approval).
        var work: Task<Void, Never>?

        init(central: CBCentral, transport: BLETransport) {
            self.central = central
            self.transport = transport
        }

        func send(_ data: Data, then: (@Sendable () -> Void)?) {
            guard !isClosed else { return }
            transport?.enqueue(data, to: self, then: then)
        }

        func close() {
            isClosed = true
            transport?.drop(self)
        }
    }

    @ObservationIgnored private let router: SessionRouter
    @ObservationIgnored private let localName: String
    @ObservationIgnored private var manager: CBPeripheralManager?
    @ObservationIgnored private let rx = CBMutableCharacteristic(
        type: BLEProtocol.rx, properties: [.write], value: nil, permissions: [.writeEncryptionRequired]
    )
    @ObservationIgnored private let tx = CBMutableCharacteristic(
        type: BLEProtocol.tx, properties: [.notify, .read], value: nil, permissions: [.readEncryptionRequired]
    )
    @ObservationIgnored private var channels: [UUID: Channel] = [:]
    /// Chunks waiting for room in the notification queue, in order; a frame's last chunk carries its completion.
    @ObservationIgnored private var outbox: [(channel: Channel, chunk: Data, then: (@Sendable () -> Void)?)] = []

    public init(router: SessionRouter, identity: Identity) {
        self.router = router
        self.localName = BLEProtocol.localName(macKeyId: identity.publicKey.keyId)
        super.init()
    }

    public func start() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    public func stop() {
        manager?.stopAdvertising()
        manager?.removeAllServices()
        manager = nil
        for channel in channels.values { channel.isClosed = true }
        channels.removeAll()
        outbox.removeAll()
    }

    // MARK: Sending

    fileprivate func enqueue(_ data: Data, to channel: Channel, then: (@Sendable () -> Void)?) {
        let chunks = BLEFraming.chunks(data, mtu: channel.central.maximumUpdateValueLength)
        for (index, chunk) in chunks.enumerated() {
            outbox.append((channel, chunk, index == chunks.count - 1 ? then : nil))
        }
        flush()
    }

    /// Pushes queued chunks until the notification queue is full; resumes on `isReady`.
    private func flush() {
        guard let manager else { return }
        while let next = outbox.first {
            if next.channel.isClosed {
                outbox.removeFirst()
                continue
            }
            guard manager.updateValue(next.chunk, for: tx, onSubscribedCentrals: [next.channel.central]) else { return }
            outbox.removeFirst()
            next.then?()
        }
    }

    fileprivate func drop(_ channel: Channel) {
        outbox.removeAll { $0.channel === channel }
        if let session = channel.session { router.closed(session) }
    }

    private func channel(for central: CBCentral) -> Channel {
        if let existing = channels[central.identifier] { return existing }
        let channel = Channel(central: central, transport: self)
        channel.session = router.open(channel)
        channels[central.identifier] = channel
        return channel
    }

    // MARK: Delegate bodies (main queue)

    private func stateChanged(_ state: CBManagerState) {
        guard let manager else { return }
        switch state {
        case .poweredOn:
            problem = nil
            let service = CBMutableService(type: BLEProtocol.service, primary: true)
            service.characteristics = [rx, tx]
            manager.removeAllServices()
            manager.add(service)
        case .poweredOff: problem = "Bluetooth is off"
        case .unauthorized: problem = "Bluetooth permission denied"
        case .unsupported: problem = "Bluetooth LE not supported"
        default: break
        }
    }

    private func serviceAdded(error: Error?) {
        if let error { return problem = "Bluetooth service failed: \(error.localizedDescription)" }
        manager?.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [BLEProtocol.service],
            CBAdvertisementDataLocalNameKey: localName,
        ])
    }

    private func received(_ requests: [CBATTRequest]) {
        guard let manager, let first = requests.first else { return }
        // One response answers the whole batch (per CoreBluetooth's contract).
        guard requests.allSatisfy({ $0.characteristic.uuid == BLEProtocol.rx && $0.offset == 0 }) else {
            return manager.respond(to: first, withResult: .requestNotSupported)
        }
        manager.respond(to: first, withResult: .success)
        for request in requests {
            let channel = channel(for: request.central)
            guard !channel.isClosed, let session = channel.session, let value = request.value else { continue }
            do {
                for frame in try channel.reassembler.append(value) {
                    let previous = channel.work
                    channel.work = Task {
                        await previous?.value
                        await self.router.receive(frame, from: session)
                    }
                }
            } catch {
                channel.close()
            }
        }
    }

    private func readRequested(_ request: CBATTRequest) {
        // Only exists so the device can force encryption (OS pairing) with a read.
        request.value = Data()
        manager?.respond(to: request, withResult: .success)
    }

    private func unsubscribed(_ central: CBCentral) {
        guard let channel = channels.removeValue(forKey: central.identifier) else { return }
        channel.isClosed = true
        drop(channel)
    }
}

extension BLETransport: CBPeripheralManagerDelegate {
    // The manager was created with the main queue, so these all run on the main actor.

    nonisolated public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let state = peripheral.state
        MainActor.assumeIsolated { stateChanged(state) }
    }

    nonisolated public func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        MainActor.assumeIsolated { serviceAdded(error: error) }
    }

    nonisolated public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        nonisolated(unsafe) let requests = requests
        MainActor.assumeIsolated { received(requests) }
    }

    nonisolated public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        nonisolated(unsafe) let request = request
        MainActor.assumeIsolated { readRequested(request) }
    }

    nonisolated public func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        nonisolated(unsafe) let central = central
        MainActor.assumeIsolated { unsubscribed(central) }
    }

    nonisolated public func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated { flush() }
    }
}
