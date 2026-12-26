import Foundation
import UIKit
import WebKit
import CoreBluetooth

final class BLEBridgeManager: NSObject, WKScriptMessageHandler, CBCentralManagerDelegate, CBPeripheralDelegate {
    private weak var webView: WKWebView?
    private weak var presenter: UIViewController?

    private var central: CBCentralManager!
    private var peripherals: [String: CBPeripheral] = [:]
    private var discoveredMap: [String: DiscoveredDevice] = [:]

    private var pendingStateWaiters: [() -> Void] = []
    private var activePicker: DevicePickerViewController?
    private var activePickerReqId: Int?

    private var connectReqMap: [String: [Int]] = [:]
    private var serviceReqMap: [String: [(reqId: Int, targetUuid: String?)]] = [:]
    private var charReqMap: [String: [(reqId: Int, serviceUuid: String, targetUuid: String?)]] = [:]
    private var notifyReqMap: [String: [(reqId: Int, enable: Bool)]] = [:]
    private var writeReqMap: [String: [Int]] = [:]
    private var readReqMap: [String: [Int]] = [:]

    private let knownDevicesKey = "takt_known_ble_uuids"
    private let obdKeywords = [
        "vlinker", "v-link", "vlink", "vgate", "obd", "icar",
        "veepeak", "konnwei", "ad60", "bfn", "elm", "ios-vlink", "carista", "obdlink"
    ]

    init(webView: WKWebView, presenter: UIViewController) {
        self.webView = webView
        self.presenter = presenter
        super.init()
        self.central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: true
        ])
    }

    // MARK: - UUID & Properties Helpers

    static func normalizedUUID(_ uuid: CBUUID) -> String {
        let s = uuid.uuidString.lowercased()
        if s.count == 4 { return "0000\(s)-0000-1000-8000-00805f9b34fb" }
        if s.count == 8 { return "\(s)-0000-1000-8000-00805f9b34fb" }
        return s
    }

    static func normalizeStringUUID(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.count == 4 { return "0000\(s)-0000-1000-8000-00805f9b34fb" }
        if s.count == 8 { return "\(s)-0000-1000-8000-00805f9b34fb" }
        return s
    }

    private func propertiesDict(_ props: CBCharacteristicProperties) -> [String: Bool] {
        return [
            "broadcast": props.contains(.broadcast),
            "read": props.contains(.read),
            "writeWithoutResponse": props.contains(.writeWithoutResponse),
            "write": props.contains(.write),
            "notify": props.contains(.notify),
            "indicate": props.contains(.indicate),
            "authenticatedSignedWrites": props.contains(.authenticatedSignedWrites),
            "reliableWrite": false,
            "writableAuxiliaries": false,
        ]
    }

    private func isLikelyObdName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return obdKeywords.contains { lower.contains($0) }
    }

    private func saveKnownDeviceId(_ id: String) {
        var list = UserDefaults.standard.stringArray(forKey: knownDevicesKey) ?? []
        list.removeAll { $0 == id }
        list.insert(id, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        UserDefaults.standard.set(list, forKey: knownDevicesKey)
    }

    // MARK: - JS Callback Dispatch

    private func jsLiteral(_ obj: Any) -> String {
        if JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        if let str = obj as? String,
           let data = try? JSONSerialization.data(withJSONObject: [str], options: []),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            return String(arr.dropFirst().dropLast())
        }
        if let b = obj as? Bool { return b ? "true" : "false" }
        if let n = obj as? NSNumber { return n.stringValue }
        return "null"
    }

    private func resolveJS(_ reqId: Int, _ payload: Any) {
        let js = "window.__taktBleResolve && window.__taktBleResolve(\(reqId), \(jsLiteral(payload)));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func rejectJS(_ reqId: Int, name: String, message: String, code: Int? = nil) {
        let codeLit = code.map { String($0) } ?? "null"
        let js = "window.__taktBleReject && window.__taktBleReject(\(reqId), \(jsLiteral(name)), \(jsLiteral(message)), \(codeLit));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func emitNotifyJS(deviceId: String, serviceUuid: String, charUuid: String, data: Data) {
        let b64 = data.base64EncodedString()
        let js = "window.__taktBleNotify && window.__taktBleNotify(\(jsLiteral(deviceId)), \(jsLiteral(serviceUuid)), \(jsLiteral(charUuid)), \(jsLiteral(b64)));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func emitDisconnectJS(deviceId: String) {
        let js = "window.__taktBleDisconnect && window.__taktBleDisconnect(\(jsLiteral(deviceId)));"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // MARK: - State Waiting

    private func whenStateReady(_ block: @escaping () -> Void) {
        if central.state != .unknown && central.state != .resetting {
            block()
            return
        }
        var executed = false
        let runOnce = {
            guard !executed else { return }
            executed = true
            block()
        }
        pendingStateWaiters.append(runOnce)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            runOnce()
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "taktBle",
              let body = message.body as? [String: Any],
              let reqId = body["reqId"] as? Int,
              let action = body["action"] as? String else {
            return
        }
        let payload = body["payload"] as? [String: Any] ?? [:]

        switch action {
        case "getAvailability":
            whenStateReady { [weak self] in
                guard let self = self else { return }
                self.resolveJS(reqId, ["available": self.central.state == .poweredOn])
            }

        case "getDevices":
            whenStateReady { [weak self] in
                guard let self = self else { return }
                let saved = UserDefaults.standard.stringArray(forKey: self.knownDevicesKey) ?? []
                let uuids = saved.compactMap { UUID(uuidString: $0) }
                let found = self.central.retrievePeripherals(withIdentifiers: uuids)
                var list: [[String: Any]] = []
                for p in found {
                    let id = p.identifier.uuidString
                    self.peripherals[id] = p
                    p.delegate = self
                    list.append(["id": id, "name": p.name ?? "已配對藍牙接頭"])
                }
                self.resolveJS(reqId, list)
            }

        case "requestDevice":
            handleRequestDevice(reqId: reqId)

        case "connect":
            handleConnect(reqId: reqId, payload: payload)

        case "disconnect":
            handleDisconnect(reqId: reqId, payload: payload)

        case "getPrimaryService":
            handleGetPrimaryServices(reqId: reqId, payload: payload, singleTarget: true)

        case "getPrimaryServices":
            handleGetPrimaryServices(reqId: reqId, payload: payload, singleTarget: false)

        case "getCharacteristic":
            handleGetCharacteristics(reqId: reqId, payload: payload, singleTarget: true)

        case "getCharacteristics":
            handleGetCharacteristics(reqId: reqId, payload: payload, singleTarget: false)

        case "startNotifications":
            handleSetNotify(reqId: reqId, payload: payload, enable: true)

        case "stopNotifications":
            handleSetNotify(reqId: reqId, payload: payload, enable: false)

        case "writeValue":
            handleWriteValue(reqId: reqId, payload: payload)

        case "readValue":
            handleReadValue(reqId: reqId, payload: payload)

        default:
            rejectJS(reqId, name: "NotSupportedError", message: "不支援的藍牙操作：\(action)")
        }
    }

    // MARK: - BLE Operations

    private func handleRequestDevice(reqId: Int) {
        whenStateReady { [weak self] in
            guard let self = self else { return }
            switch self.central.state {
            case .poweredOn:
                break
            case .unauthorized:
                self.rejectJS(reqId, name: "SecurityError", message: "TAKT 沒有藍牙權限，請到 iPhone「設定 → TAKT」開啟藍牙權限。", code: 3)
                return
            case .poweredOff:
                self.rejectJS(reqId, name: "SecurityError", message: "iPhone 藍牙目前關閉，請先開啟藍牙再試一次。", code: 4)
                return
            case .unsupported:
                self.rejectJS(reqId, name: "NotSupportedError", message: "這台裝置不支援低功耗藍牙（BLE）。")
                return
            default:
                self.rejectJS(reqId, name: "SecurityError", message: "藍牙尚未就緒，請稍後再試一次。", code: 4)
                return
            }

            if let prevReq = self.activePickerReqId {
                self.rejectJS(prevReq, name: "AbortError", message: "已取消前一次選擇", code: 5)
                self.activePicker?.dismiss(animated: false)
                self.activePicker = nil
                self.activePickerReqId = nil
            }

            self.discoveredMap.removeAll()
            let picker = DevicePickerViewController()
            picker.onSelect = { [weak self] peripheral in
                guard let self = self else { return }
                self.central.stopScan()
                let id = peripheral.identifier.uuidString
                self.peripherals[id] = peripheral
                peripheral.delegate = self
                self.saveKnownDeviceId(id)
                let req = self.activePickerReqId
                self.activePicker = nil
                self.activePickerReqId = nil
                if let req = req {
                    self.resolveJS(req, [
                        "id": id,
                        "name": peripheral.name ?? self.discoveredMap[id]?.name ?? "藍牙接頭"
                    ])
                }
            }
            picker.onCancel = { [weak self] in
                guard let self = self else { return }
                self.central.stopScan()
                let req = self.activePickerReqId
                self.activePicker = nil
                self.activePickerReqId = nil
                if let req = req {
                    self.rejectJS(req, name: "AbortError", message: "已取消選擇藍牙接頭", code: 5)
                }
            }
            picker.onRescan = { [weak self] in
                guard let self = self else { return }
                self.discoveredMap.removeAll()
                self.startScanning()
            }

            self.activePicker = picker
            self.activePickerReqId = reqId

            let nav = UINavigationController(rootViewController: picker)
            nav.modalPresentationStyle = .pageSheet
            if let sheet = nav.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            self.presenter?.present(nav, animated: true)
            self.startScanning()
        }
    }

    private func startScanning() {
        central.stopScan()
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: true
        ])
    }

    private func handleConnect(reqId: Int, payload: [String: Any]) {
        guard let deviceId = payload["deviceId"] as? String,
              let peripheral = peripherals[deviceId] else {
            rejectJS(reqId, name: "NotFoundError", message: "找不到指定的藍牙裝置，請重新選擇。")
            return
        }
        peripheral.delegate = self
        if peripheral.state == .connected {
            resolveJS(reqId, ["connected": true])
            return
        }
        connectReqMap[deviceId, default: []].append(reqId)
        central.connect(peripheral, options: nil)
    }

    private func handleDisconnect(reqId: Int, payload: [String: Any]) {
        if let deviceId = payload["deviceId"] as? String,
           let peripheral = peripherals[deviceId] {
            central.cancelPeripheralConnection(peripheral)
        }
        resolveJS(reqId, ["disconnected": true])
    }

    private func handleGetPrimaryServices(reqId: Int, payload: [String: Any], singleTarget: Bool) {
        guard let deviceId = payload["deviceId"] as? String,
              let peripheral = peripherals[deviceId],
              peripheral.state == .connected else {
            rejectJS(reqId, name: "NetworkError", message: "藍牙裝置尚未連線")
            return
        }
        let targetUuid = singleTarget ? (payload["serviceUuid"] as? String).map(Self.normalizeStringUUID) : nil

        if let existing = peripheral.services, !existing.isEmpty {
            if let target = targetUuid {
                if let match = existing.first(where: { Self.normalizedUUID($0.uuid) == target }) {
                    resolveJS(reqId, ["uuid": Self.normalizedUUID(match.uuid)])
                    return
                }
            } else {
                let list = existing.map { ["uuid": Self.normalizedUUID($0.uuid)] }
                resolveJS(reqId, list)
                return
            }
        }

        serviceReqMap[deviceId, default: []].append((reqId: reqId, targetUuid: targetUuid))
        if let target = targetUuid {
            peripheral.discoverServices([CBUUID(string: target)])
        } else {
            peripheral.discoverServices(nil)
        }
    }

    private func findService(_ peripheral: CBPeripheral, serviceUuid: String) -> CBService? {
        let norm = Self.normalizeStringUUID(serviceUuid)
        return peripheral.services?.first(where: { Self.normalizedUUID($0.uuid) == norm })
    }

    private func findCharacteristic(_ peripheral: CBPeripheral, serviceUuid: String, charUuid: String) -> CBCharacteristic? {
        guard let service = findService(peripheral, serviceUuid: serviceUuid) else { return nil }
        let norm = Self.normalizeStringUUID(charUuid)
        return service.characteristics?.first(where: { Self.normalizedUUID($0.uuid) == norm })
    }

    private func handleGetCharacteristics(reqId: Int, payload: [String: Any], singleTarget: Bool) {
        guard let deviceId = payload["deviceId"] as? String,
              let serviceUuid = payload["serviceUuid"] as? String,
              let peripheral = peripherals[deviceId],
              peripheral.state == .connected,
              let service = findService(peripheral, serviceUuid: serviceUuid) else {
            rejectJS(reqId, name: "NotFoundError", message: "找不到指定的藍牙服務")
            return
        }
        let normService = Self.normalizedUUID(service.uuid)
        let targetUuid = singleTarget ? (payload["charUuid"] as? String).map(Self.normalizeStringUUID) : nil

        if let chars = service.characteristics, !chars.isEmpty {
            if let target = targetUuid {
                if let match = chars.first(where: { Self.normalizedUUID($0.uuid) == target }) {
                    resolveJS(reqId, [
                        "uuid": Self.normalizedUUID(match.uuid),
                        "properties": propertiesDict(match.properties)
                    ])
                    return
                }
            } else {
                let list = chars.map { [
                    "uuid": Self.normalizedUUID($0.uuid),
                    "properties": propertiesDict($0.properties)
                ] as [String: Any] }
                resolveJS(reqId, list)
                return
            }
        }

        charReqMap[deviceId, default: []].append((reqId: reqId, serviceUuid: normService, targetUuid: targetUuid))
        if let target = targetUuid {
            peripheral.discoverCharacteristics([CBUUID(string: target)], for: service)
        } else {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    private func charKey(_ deviceId: String, _ serviceUuid: String, _ charUuid: String) -> String {
        return "\(deviceId)|\(Self.normalizeStringUUID(serviceUuid))|\(Self.normalizeStringUUID(charUuid))"
    }

    private func handleSetNotify(reqId: Int, payload: [String: Any], enable: Bool) {
        guard let deviceId = payload["deviceId"] as? String,
              let serviceUuid = payload["serviceUuid"] as? String,
              let charUuid = payload["charUuid"] as? String,
              let peripheral = peripherals[deviceId],
              peripheral.state == .connected,
              let ch = findCharacteristic(peripheral, serviceUuid: serviceUuid, charUuid: charUuid) else {
            rejectJS(reqId, name: "NotFoundError", message: "找不到指定的藍牙通知通道")
            return
        }
        if ch.isNotifying == enable {
            resolveJS(reqId, ["notifying": enable])
            return
        }
        let key = charKey(deviceId, serviceUuid, charUuid)
        notifyReqMap[key, default: []].append((reqId: reqId, enable: enable))
        peripheral.setNotifyValue(enable, for: ch)
    }

    private func handleWriteValue(reqId: Int, payload: [String: Any]) {
        guard let deviceId = payload["deviceId"] as? String,
              let serviceUuid = payload["serviceUuid"] as? String,
              let charUuid = payload["charUuid"] as? String,
              let b64 = payload["data"] as? String,
              let data = Data(base64Encoded: b64),
              let peripheral = peripherals[deviceId],
              peripheral.state == .connected,
              let ch = findCharacteristic(peripheral, serviceUuid: serviceUuid, charUuid: charUuid) else {
            rejectJS(reqId, name: "NetworkError", message: "藍牙寫入失敗：裝置未連線或通道無效")
            return
        }

        let wantResp = (payload["withResponse"] as? Bool) ?? true
        let writeType: CBCharacteristicWriteType
        if wantResp && ch.properties.contains(.write) {
            writeType = .withResponse
        } else if !wantResp && ch.properties.contains(.writeWithoutResponse) {
            writeType = .withoutResponse
        } else if ch.properties.contains(.writeWithoutResponse) {
            writeType = .withoutResponse
        } else {
            writeType = .withResponse
        }

        let maxLen = max(20, peripheral.maximumWriteValueLength(for: writeType))
        if writeType == .withoutResponse {
            var offset = 0
            while offset < data.count {
                let end = min(offset + maxLen, data.count)
                let chunk = data.subdata(in: offset..<end)
                peripheral.writeValue(chunk, for: ch, type: .withoutResponse)
                offset = end
            }
            resolveJS(reqId, ["ok": true])
        } else {
            let key = charKey(deviceId, serviceUuid, charUuid)
            writeReqMap[key, default: []].append(reqId)
            peripheral.writeValue(data, for: ch, type: .withResponse)
        }
    }

    private func handleReadValue(reqId: Int, payload: [String: Any]) {
        guard let deviceId = payload["deviceId"] as? String,
              let serviceUuid = payload["serviceUuid"] as? String,
              let charUuid = payload["charUuid"] as? String,
              let peripheral = peripherals[deviceId],
              peripheral.state == .connected,
              let ch = findCharacteristic(peripheral, serviceUuid: serviceUuid, charUuid: charUuid) else {
            rejectJS(reqId, name: "NetworkError", message: "藍牙讀取失敗")
            return
        }
        let key = charKey(deviceId, serviceUuid, charUuid)
        readReqMap[key, default: []].append(reqId)
        peripheral.readValue(for: ch)
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .unknown && central.state != .resetting {
            let waiters = pendingStateWaiters
            pendingStateWaiters.removeAll()
            waiters.forEach { $0() }
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue
        guard rssiVal != 127 else { return }

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let rawName = (peripheral.name ?? advName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawName.isEmpty else { return }

        let id = peripheral.identifier.uuidString
        peripherals[id] = peripheral
        let likely = isLikelyObdName(rawName)
        discoveredMap[id] = DiscoveredDevice(peripheral: peripheral, name: rawName, rssi: rssiVal, isObdLikely: likely)

        let sorted = discoveredMap.values.sorted { a, b in
            if a.isObdLikely != b.isObdLikely { return a.isObdLikely }
            return a.rssi > b.rssi
        }
        activePicker?.updateDevices(sorted)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier.uuidString
        let reqs = connectReqMap.removeValue(forKey: id) ?? []
        for req in reqs {
            resolveJS(req, ["connected": true])
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier.uuidString
        let reqs = connectReqMap.removeValue(forKey: id) ?? []
        let msg = error?.localizedDescription ?? "藍牙連線失敗"
        for req in reqs {
            rejectJS(req, name: "NetworkError", message: msg)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier.uuidString

        for req in connectReqMap.removeValue(forKey: id) ?? [] {
            rejectJS(req, name: "NetworkError", message: "藍牙連線已中斷")
        }
        for item in serviceReqMap.removeValue(forKey: id) ?? [] {
            rejectJS(item.reqId, name: "NetworkError", message: "藍牙連線已中斷")
        }
        for item in charReqMap.removeValue(forKey: id) ?? [] {
            rejectJS(item.reqId, name: "NetworkError", message: "藍牙連線已中斷")
        }
        let prefix = id + "|"
        for k in Array(notifyReqMap.keys) where k.hasPrefix(prefix) {
            for item in notifyReqMap.removeValue(forKey: k) ?? [] {
                rejectJS(item.reqId, name: "NetworkError", message: "藍牙連線已中斷")
            }
        }
        for k in Array(writeReqMap.keys) where k.hasPrefix(prefix) {
            for req in writeReqMap.removeValue(forKey: k) ?? [] {
                rejectJS(req, name: "NetworkError", message: "藍牙連線已中斷")
            }
        }
        for k in Array(readReqMap.keys) where k.hasPrefix(prefix) {
            for req in readReqMap.removeValue(forKey: k) ?? [] {
                rejectJS(req, name: "NetworkError", message: "藍牙連線已中斷")
            }
        }

        emitDisconnectJS(deviceId: id)
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let id = peripheral.identifier.uuidString
        let pending = serviceReqMap.removeValue(forKey: id) ?? []
        guard !pending.isEmpty else { return }

        if let error = error {
            for item in pending {
                rejectJS(item.reqId, name: "NotFoundError", message: error.localizedDescription)
            }
            return
        }

        let services = peripheral.services ?? []
        for item in pending {
            if let target = item.targetUuid {
                if let match = services.first(where: { Self.normalizedUUID($0.uuid) == target }) {
                    resolveJS(item.reqId, ["uuid": Self.normalizedUUID(match.uuid)])
                } else {
                    rejectJS(item.reqId, name: "NotFoundError", message: "找不到藍牙服務 \(target)")
                }
            } else {
                let list = services.map { ["uuid": Self.normalizedUUID($0.uuid)] }
                resolveJS(item.reqId, list)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let id = peripheral.identifier.uuidString
        let normService = Self.normalizedUUID(service.uuid)
        guard var all = charReqMap[id] else { return }

        let matched = all.filter { $0.serviceUuid == normService }
        all.removeAll { $0.serviceUuid == normService }
        if all.isEmpty { charReqMap.removeValue(forKey: id) } else { charReqMap[id] = all }

        if let error = error {
            for item in matched {
                rejectJS(item.reqId, name: "NotFoundError", message: error.localizedDescription)
            }
            return
        }

        let chars = service.characteristics ?? []
        for item in matched {
            if let target = item.targetUuid {
                if let ch = chars.first(where: { Self.normalizedUUID($0.uuid) == target }) {
                    resolveJS(item.reqId, [
                        "uuid": Self.normalizedUUID(ch.uuid),
                        "properties": propertiesDict(ch.properties)
                    ])
                } else {
                    rejectJS(item.reqId, name: "NotFoundError", message: "找不到藍牙特徵值 \(target)")
                }
            } else {
                let list = chars.map { [
                    "uuid": Self.normalizedUUID($0.uuid),
                    "properties": propertiesDict($0.properties)
                ] as [String: Any] }
                resolveJS(item.reqId, list)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let service = characteristic.service else { return }
        let id = peripheral.identifier.uuidString
        let key = charKey(id, Self.normalizedUUID(service.uuid), Self.normalizedUUID(characteristic.uuid))
        let pending = notifyReqMap.removeValue(forKey: key) ?? []
        for item in pending {
            if let error = error {
                rejectJS(item.reqId, name: "OperationError", message: error.localizedDescription)
            } else {
                resolveJS(item.reqId, ["notifying": characteristic.isNotifying])
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let service = characteristic.service else { return }
        let id = peripheral.identifier.uuidString
        let key = charKey(id, Self.normalizedUUID(service.uuid), Self.normalizedUUID(characteristic.uuid))
        guard var queue = writeReqMap[key], !queue.isEmpty else { return }
        let reqId = queue.removeFirst()
        if queue.isEmpty { writeReqMap.removeValue(forKey: key) } else { writeReqMap[key] = queue }

        if let error = error {
            rejectJS(reqId, name: "OperationError", message: error.localizedDescription)
        } else {
            resolveJS(reqId, ["ok": true])
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let service = characteristic.service else { return }
        let id = peripheral.identifier.uuidString
        let sUuid = Self.normalizedUUID(service.uuid)
        let cUuid = Self.normalizedUUID(characteristic.uuid)
        let key = charKey(id, sUuid, cUuid)

        if var reads = readReqMap[key], !reads.isEmpty {
            let reqId = reads.removeFirst()
            if reads.isEmpty { readReqMap.removeValue(forKey: key) } else { readReqMap[key] = reads }
            if let error = error {
                rejectJS(reqId, name: "OperationError", message: error.localizedDescription)
            } else {
                let b64 = (characteristic.value ?? Data()).base64EncodedString()
                resolveJS(reqId, ["data": b64])
            }
        }

        if error == nil, let value = characteristic.value, !value.isEmpty {
            emitNotifyJS(deviceId: id, serviceUuid: sUuid, charUuid: cUuid, data: value)
        }
    }
}
