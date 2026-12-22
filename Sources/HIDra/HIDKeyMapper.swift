import Foundation
import HIDraCore
import IOKit.hid
import IOKit.hidsystem

/// 키 → 키 매핑을 HID 레벨(hidutil과 같은 자리)에 적용한다. 드라이버도 권한도 필요 없고 암호 입력창에서도 동작한다.
///
/// 매핑은 HIDra가 죽어도 시스템에 남으므로, 적용 전 상태(baseline)를 저장해 두고 종료할 때 되돌린다.
final class HIDKeyMapper {
    private let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private let defaults: UserDefaults
    private static let sourceKey = "HIDKeyboardModifierMappingSrc", destinationKey = "HIDKeyboardModifierMappingDst"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var current: [HIDMapping] {
        let raw = IOHIDEventSystemClientCopyProperty(client, kIOHIDUserKeyUsageMapKey as CFString)
        return Self.decode(raw)
    }

    func apply(_ mappings: [HIDMapping]) {
        let now = current
        // applied가 남아 있으면 비정상 종료 후 재실행된 것이므로, 그때 저장한 baseline이 여전히 진짜 원래 상태다.
        if defaults.object(forKey: "hid.applied") == nil { store(now, "hid.baseline") }
        guard Set(now) != Set(mappings) else {
            store(mappings, "hid.applied")
            return
        }
        if set(mappings) {
            store(mappings, "hid.applied")
            Log.info("키 매핑 적용: \(mappings.count)개")
        } else {
            Log.error("키 매핑 적용 실패 (IOHIDEventSystemClientSetProperty)")
        }
    }

    func restore() {
        guard defaults.object(forKey: "hid.applied") != nil else { return }
        let baseline = load("hid.baseline") ?? []
        if set(baseline) { Log.info("키 매핑을 원래 상태로 복원: \(baseline.count)개") }
        defaults.removeObject(forKey: "hid.applied")
        defaults.removeObject(forKey: "hid.baseline")
    }

    @discardableResult
    func set(_ mappings: [HIDMapping]) -> Bool {
        let value = mappings.map { [Self.sourceKey: $0.source, Self.destinationKey: $0.destination] }
        return IOHIDEventSystemClientSetProperty(client, kIOHIDUserKeyUsageMapKey as CFString, value as CFArray)
    }

    private func store(_ m: [HIDMapping], _ key: String) {
        defaults.set(m.map { [String($0.source), String($0.destination)] }, forKey: key)
    }
    private func load(_ key: String) -> [HIDMapping]? {
        (defaults.array(forKey: key) as? [[String]])?.compactMap {
            guard $0.count == 2, let s = UInt64($0[0]), let d = UInt64($0[1]) else { return nil }
            return HIDMapping(source: s, destination: d)
        }
    }
    private static func decode(_ raw: Any?) -> [HIDMapping] {
        ((raw as? [[String: Any]]) ?? []).compactMap {
            guard let s = ($0[sourceKey] as? NSNumber)?.uint64Value,
                  let d = ($0[destinationKey] as? NSNumber)?.uint64Value else { return nil }
            return HIDMapping(source: s, destination: d)
        }
    }
}
