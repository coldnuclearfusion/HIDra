import AppKit
import Carbon
import HIDraCore
import ServiceManagement

enum NSWorkspaceBridge {
    static func openMissionControl() {
        NSWorkspace.shared.open(URL(filePath: "/System/Applications/Mission Control.app"))
    }
}

/// HIDra가 쓰는 권한은 하나뿐이다. 이름은 macOS 버전에 따라 다르다.
/// - 27.3 이상: "시스템 및 앱 보호 기능 오버라이드". "손쉬운 사용"은 Apple의 자격을 받은 보조 기술 앱 전용이 됐다.
/// - 그 이전: "손쉬운 사용"
enum Permissions {
    /// 27.3에서도 이 주소가 "시스템 및 앱 보호 기능 오버라이드"를 연다. (`Privacy_AccessibilityApps`는 보조 기술 전용 화면)
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    static var usesOverridePane: Bool {
        if #available(macOS 27.3, *) { true } else { false }
    }
    static var name: String { usesOverridePane ? "시스템 및 앱 보호 기능 오버라이드" : "손쉬운 사용" }

    /// Mac 전체에 대한 허용 여부. 27.3부터 `AXIsProcessTrusted()`는 앱 하나만 허용해도 true라서 쓸 수 없다.
    static var accessibility: Bool { check(prompt: false) }

    /// "앱 선택"으로 일부 앱만 허용한 상태. 이벤트 탭은 전체 허용이 있어야 동작한다.
    static var isPartial: Bool { usesOverridePane && !accessibility && AXIsProcessTrusted() }

    private static func check(prompt: Bool) -> Bool {
        var options: [CFString: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): prompt]
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier] = kAXTrustedCheckTargetAllApplications
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// 27.3부터는 자격 없는 앱이 요청해도 안내창이 뜨지 않을 수 있고, 설정의 "최근 요청"에만 오른다.
    /// 버튼이 무반응으로 보이지 않도록 설정 화면을 직접 연다.
    static func requestAccessibility() {
        guard !check(prompt: true) else { return }
        Log.info("권한 요청: \(name)")
        if usesOverridePane { openSettings() }
    }

    static func openSettings() { NSWorkspace.shared.open(settingsURL) }

    /// 서명이 바뀌어 목록에는 켜져 있는데 동작하지 않을 때, HIDra 항목만 지운다.
    static func reset() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/tccutil")
        p.arguments = ["reset", "Accessibility", id]
        do {
            try p.run()
            p.waitUntilExit()
            Log.info("권한 초기화: 종료 코드 \(p.terminationStatus)")
        } catch { Log.error("tccutil 실행 실패: \(error.localizedDescription)") }
    }

    static var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { try newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            catch { Log.error("로그인 시 실행 설정 실패: \(error.localizedDescription)") }
        }
    }
}

/// macOS "이전 입력 소스 선택" 단축키. 한/영 키를 F18로 매핑하면 실제 전환은 시스템이 한다.
enum InputSourceShortcut {
    struct Value: Codable, Equatable {
        var enabled: Bool, character: UInt16, keyCode: UInt16, modifiers: UInt32
        /// 키보드에 없는 키라 다른 용도와 겹치지 않는다.
        static let f18 = Value(enabled: true, character: 0xFFFF, keyCode: 79, modifiers: 0x80_0000)
        /// 한 번도 바꾼 적 없는 Mac에는 저장된 값이 없다. 그때의 macOS 기본값.
        static let controlSpace = Value(enabled: true, character: 32, keyCode: 49, modifiers: 0x4_0000)
    }

    private static let id = "60", name = "AppleSymbolicHotKeys", previousKey = "inputShortcut.previous"
    private static let domain = "com.apple.symbolichotkeys" as CFString

    static var current: Value {
        CFPreferencesAppSynchronize(domain)
        guard let all = CFPreferencesCopyAppValue(name as CFString, domain) as? [String: Any], let entry = all[id] as? [String: Any],
              let p = (entry["value"] as? [String: Any])?["parameters"] as? [NSNumber], p.count == 3 else { return .controlSpace }
        return Value(enabled: (entry["enabled"] as? NSNumber)?.boolValue ?? false, character: UInt16(truncatingIfNeeded: p[0].intValue),
                     keyCode: UInt16(truncatingIfNeeded: p[1].intValue), modifiers: UInt32(truncatingIfNeeded: p[2].intValue))
    }

    /// 조합키 없이 키 하나로 된 단축키일 때 그 키. 한/영 키로 이을 수 있는 것은 이 경우뿐이다.
    static var key: Key? {
        let v = current
        guard v.enabled, v.modifiers & 0x1E_0000 == 0 else { return nil }
        return Keys.all.first { $0.keyCode == Int64(v.keyCode) }
    }

    @discardableResult
    static func set(_ v: Value) -> Bool {
        guard PrivateAPI.setSystemShortcut(60, enabled: v.enabled, character: v.character, keyCode: v.keyCode, modifiers: v.modifiers) else { return false }
        var all = CFPreferencesCopyAppValue(name as CFString, domain) as? [String: Any] ?? [:]
        all[id] = ["enabled": v.enabled, "value": ["type": "standard", "parameters": [Int(v.character), Int(v.keyCode), Int(v.modifiers)]] as [String: Any]] as [String: Any]
        CFPreferencesSetAppValue(name as CFString, all as CFDictionary, domain)
        return CFPreferencesAppSynchronize(domain)
    }

    /// F18로 바꾸고 원래 값을 기억해 둔다.
    static func useF18() -> Bool {
        let before = current
        guard set(.f18) else { return false }
        if before != .f18 { UserDefaults.standard.set(try? JSONEncoder().encode(before), forKey: previousKey) }
        return true
    }

    /// HIDra가 바꾼 것만 되돌린다. 그 뒤에 사용자가 직접 바꿨으면 그대로 둔다.
    static func restorePrevious() {
        guard let data = UserDefaults.standard.data(forKey: previousKey) else { return }
        UserDefaults.standard.removeObject(forKey: previousKey)
        if current == .f18, let before = try? JSONDecoder().decode(Value.self, from: data) { set(before) }
    }
}

/// 누르는 순간의 한/영 전환. 실측(`integration-test.sh --measure-input`, `--stress-input`)으로 고른 방식이다.
/// - macOS 단축키는 키를 뗄 때 동작하고, 0.4초쯤 누르고 있으면 떼도 무시된다. 그래서 누르는 순간 "눌렀다 뗌"을 대신 보낸다.
/// - `TISSelectInputSource`로 직접 바꾸면 메뉴 막대 표시만 바뀌고 실제 입력은 그대로인 경우가 있다. 단축키가 실패했을 때만 쓴다.
@MainActor
enum InputSource {
    static var current: String? { id(TISCopyCurrentKeyboardInputSource().takeRetainedValue()) }

    /// 전환이 앞에 있는 앱까지 전달된 뒤 completion을 부른다.
    static func switchNext(key: Int64, completion: @escaping @MainActor () -> Void) {
        let before = current, deadline = ContinuousClock.now + .milliseconds(120)
        HookEngine.press(key)
        func poll() {
            if current != before {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { completion() }
            } else if ContinuousClock.now < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { poll() }
            } else {
                Log.info("입력 소스 단축키가 듣지 않아 직접 전환")
                selectOther(than: before)
                completion()
            }
        }
        poll()
    }

    private static var enabled: [TISInputSource] {
        let filter = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
                      kTISPropertyInputSourceIsSelectCapable: true, kTISPropertyInputSourceIsEnabled: true] as CFDictionary
        return TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    }
    /// 입력 소스가 하나뿐이면 바꿀 대상이 없다.
    static var canSwitch: Bool { enabled.count > 1 }

    private static func selectOther(than current: String?) {
        if let target = enabled.first(where: { id($0) != current }) { TISSelectInputSource(target) }
    }

    private static func id(_ source: TISInputSource) -> String? {
        TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }
}
