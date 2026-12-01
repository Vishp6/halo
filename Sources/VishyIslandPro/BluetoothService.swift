import AppKit
import IOBluetooth
import Combine

/// A brief island pop-out when a Bluetooth device connects. No standalone
/// circle, no battery readout, and no disconnect alert.
@MainActor
final class BluetoothService: NSObject, ObservableObject {
    /// name and a simple SF Symbol for the connecting device.
    var onConnect: ((String, String) -> Void)?

    private var started = false
    private var connectToken: IOBluetoothUserNotification?
    private var disconnects: [IOBluetoothUserNotification] = []
    private var poll: AnyCancellable?
    private var knownConnected: Set<String> = []
    /// Connect notifications fire for already-connected devices at register
    /// time; ignore those so launch doesn't pop "Connected" cards.
    private var primingUntil = Date.distantPast

    override init() { super.init() }

    func start() {
        guard !started else { return }
        started = true
        knownConnected = Set(Self.connectedAddresses())
        primingUntil = Date().addingTimeInterval(1.0)
        connectToken = IOBluetoothDevice.register(forConnectNotifications: self,
                                                  selector: #selector(connected(_:device:)))
        reregisterDisconnects()
        // Quiet reconcile so a reconnect can pop after a missed disconnect.
        poll = Timer.publish(every: 8, tolerance: 2, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.reregisterDisconnects()
                self?.reconcile()
            }
        AppLog.write("bluetooth: watching connections (\(knownConnected.count) currently connected)")
    }

    func stop() {
        started = false
        connectToken?.unregister()
        connectToken = nil
        disconnects.forEach { $0.unregister() }
        disconnects = []
        poll = nil
    }

    @objc private func connected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = Self.normalize(device.addressString)
        // Registering for connect notifications also fires for devices that
        // were already connected when we started; don't pop those.
        if Date() < primingUntil || knownConnected.contains(address) {
            knownConnected.insert(address)
            reregisterDisconnects()
            return
        }
        knownConnected.insert(address)
        let name = (device.name as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleName = (name?.isEmpty == false) ? name! : "Bluetooth device"
        AppLog.write("bluetooth: connected \(Self.kindSymbol(device).1)")
        onConnect?(titleName, Self.kindSymbol(device).0)
        reregisterDisconnects()
    }

    @objc private func disconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        knownConnected.remove(Self.normalize(device.addressString))
        reregisterDisconnects()
    }

    private func reregisterDisconnects() {
        disconnects.forEach { $0.unregister() }
        disconnects = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap {
            $0.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        }
    }

    private func reconcile() {
        // Forget devices that have left, quietly, so a later reconnect can pop.
        // Missed connects are not popped from the poll — only the connect
        // notification drives the island, so a launch or a missed event never
        // produces a surprise card.
        knownConnected = knownConnected.intersection(Set(Self.connectedAddresses()))
    }


    private static func connectedAddresses() -> [String] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [])
            .filter { $0.isConnected() }
            .map { Self.normalize($0.addressString) }
            .filter { !$0.isEmpty }
    }

    private static func normalize(_ address: String?) -> String {
        (address ?? "").lowercased().replacingOccurrences(of: "[^0-9a-f]", with: "", options: .regularExpression)
    }

    /// Simple icon and a kind label for the log (not shown in the pop-out).
    private static func kindSymbol(_ device: IOBluetoothDevice) -> (String, String) {
        let clazz = device.classOfDevice
        let major = (clazz >> 8) & 0x1F
        let minor = (clazz >> 2) & 0x3F
        if major == 4 { // audio / video
            // 0x01 headphones, 0x05/0x06 headphones / hifi, 0x04 wearable headset
            if minor == 1 || minor == 5 || minor == 6 || minor == 4 { return ("headphones", "headphones") }
            return ("airpodspro", "headphones")
        }
        if major == 5 { // peripheral
            if minor & 0x10 != 0 { return ("keyboard.fill", "keyboard") }
            if minor & 0x20 != 0 { return ("computermouse.fill", "mouse") }
            if minor & 0x08 != 0 { return ("gamecontroller.fill", "controller") }
        }
        if major == 1 { return ("laptopcomputer", "computer") } // computer
        if major == 2 { return ("iphone", "phone") }
        return ("antenna.radiowaves.left.and.right", "device")
    }
}
