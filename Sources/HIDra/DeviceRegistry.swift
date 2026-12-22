import Foundation
import HIDraCore
import IOKit.hid
import IOKit.hidsystem

struct PointingDevice: Hashable, Identifiable {
    let name: String
    let vendorID: Int
    let productID: Int
    let isTrackpad: Bool
    var id: String { DeviceRule(name: name, vendorID: vendorID, productID: productID).id }
}

/// 연결된 포인팅 장치 목록과, 이벤트의 발신 ID → 장치 변환. 이벤트 탭 스레드와 메인 스레드가 함께 쓴다.
final class DeviceRegistry: @unchecked Sendable {
    private let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private let lock = NSLock()
    private var bySender: [UInt64: PointingDevice] = [:]
    private var unknown = Set<UInt64>()
    private var inspected = Set<UInt64>() // 메인 스레드 전용
    private var originalAcceleration: [UInt64: (key: String, value: CFTypeRef)] = [:]

    var devices: [PointingDevice] {
        lock.withLock { Array(Set(bySender.values)) }.sorted { $0.name < $1.name }
    }

    func refresh() {
        // 센서까지 합치면 서비스가 백 개가 넘는다. 새로 나타난 것만 속성을 읽는다.
        let current = services.compactMap { s in Self.registryID(s).map { ($0, s) } }
        let ids = Set(current.map(\.0))
        guard ids != inspected else { return }
        var found = lock.withLock { bySender.filter { ids.contains($0.key) } }
        for (id, s) in current where !inspected.contains(id) && Self.isPointing(s) { found[id] = Self.describe(s) }
        inspected = ids
        lock.withLock { bySender = found; unknown.removeAll() }
    }

    func device(sender: UInt64) -> PointingDevice? {
        lock.lock()
        if let d = bySender[sender] { lock.unlock(); return d }
        let skip = unknown.contains(sender)
        lock.unlock()
        if skip { return nil }
        // 방금 연결된 장치일 수 있으니 한 번만 다시 찾는다.
        for s in services where Self.registryID(s) == sender {
            let d = Self.describe(s)
            lock.withLock { bySender[sender] = d }
            return d
        }
        lock.withLock { _ = unknown.insert(sender) }
        return nil
    }

    /// 규칙에 맞는 장치의 가속을 끄고, 규칙이 빠진 장치는 원래 값으로 되돌린다.
    func applyAcceleration(_ config: MouseConfig?) {
        guard !originalAcceleration.isEmpty || config?.devices.contains(where: \.disableAcceleration) == true else { return }
        for s in services where Self.isPointing(s) {
            guard let id = Self.registryID(s) else { continue }
            let d = Self.describe(s)
            let off = config?.rule(name: d.name, vendorID: d.vendorID, productID: d.productID)?.disableAcceleration ?? false
            if off, originalAcceleration[id] == nil {
                let key = Self.property(s, "HIDPointerAccelerationType") as? String ?? "HIDMouseAcceleration"
                guard let old = IOHIDServiceClientCopyProperty(s, key as CFString) else { continue }
                if IOHIDServiceClientSetProperty(s, key as CFString, NSNumber(value: -65536)) {
                    originalAcceleration[id] = (key, old)
                    Log.info("포인터 가속 끔: \(d.vendorID):\(d.productID)")
                } else {
                    Log.error("포인터 가속 설정 실패: \(d.vendorID):\(d.productID)")
                }
            } else if !off, let old = originalAcceleration.removeValue(forKey: id) {
                IOHIDServiceClientSetProperty(s, old.key as CFString, old.value)
            }
        }
    }

    private var services: [IOHIDServiceClient] {
        (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? []
    }
    private static func property(_ s: IOHIDServiceClient, _ key: String) -> Any? {
        IOHIDServiceClientCopyProperty(s, key as CFString)
    }
    private static func registryID(_ s: IOHIDServiceClient) -> UInt64? {
        (IOHIDServiceClientGetRegistryID(s) as? NSNumber)?.uint64Value
    }
    private static func isPointing(_ s: IOHIDServiceClient) -> Bool {
        IOHIDServiceClientConformsTo(s, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0
            || IOHIDServiceClientConformsTo(s, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Pointer)) != 0
            || (property(s, "HIDPointerAccelerationType") as? String) != nil
    }
    private static func describe(_ s: IOHIDServiceClient) -> PointingDevice {
        let name = property(s, kIOHIDProductKey) as? String ?? "이름 없는 장치"
        return PointingDevice(
            name: name,
            vendorID: (property(s, kIOHIDVendorIDKey) as? NSNumber)?.intValue ?? 0,
            productID: (property(s, kIOHIDProductIDKey) as? NSNumber)?.intValue ?? 0,
            isTrackpad: name.localizedCaseInsensitiveContains("trackpad"))
    }
}
