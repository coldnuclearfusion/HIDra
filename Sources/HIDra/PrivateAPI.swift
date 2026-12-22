import ApplicationServices
import Foundation

/// 공개 API가 없는 기능은 전부 이 파일에만 둔다. macOS 업데이트로 뭔가 깨지면 여기부터 본다.
/// 심볼이 사라져도 크래시하지 않도록 dlsym으로 찾고, 없으면 해당 기능만 빠진다. `--diagnose`가 누락을 보고한다.
enum PrivateAPI {
    private static let handle: UnsafeMutableRawPointer? = {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        return UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    }()

    private static func load<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(handle, name).map { unsafeBitCast($0, to: type) }
    }

    // MARK: 이벤트 → 장치

    private typealias CopyHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetSenderID = @convention(c) (CFTypeRef) -> UInt64
    private static let copyHIDEvent = load("CGEventCopyIOHIDEvent", as: CopyHIDEvent.self)
    private static let getSenderID = load("IOHIDEventGetSenderID", as: GetSenderID.self)

    /// 이벤트를 만든 물리 장치의 IORegistry ID. 소프트웨어가 만든 이벤트면 nil.
    static func senderID(of event: CGEvent) -> UInt64? {
        guard let hid = copyHIDEvent?(event)?.takeRetainedValue(), let id = getSenderID?(hid), id != 0 else { return nil }
        return id
    }

    // MARK: 창

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias CreateWithToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let getWindow = load("_AXUIElementGetWindow", as: GetWindow.self)
    private static let createWithToken = load("_AXUIElementCreateWithRemoteToken", as: CreateWithToken.self)
    private static let mainConnection = load("CGSMainConnectionID", as: MainConnection.self)
    private static let copySpaces = load("CGSCopySpacesForWindows", as: CopySpaces.self)

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// kAXWindows는 현재 Space의 창만 돌려준다. 다른 Space의 창은 앱 내부 요소 번호로 직접 만들어 확인한다.
    static func element(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636F_636F)) { Data($0) })
        token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
        return createWithToken?(token as CFData)?.takeRetainedValue()
    }

    /// 창이 속한 Space 목록. 비어 있으면 비활성 탭이나 유령 창이다. API가 없으면 nil.
    static func spaces(of window: CGWindowID) -> [Int]? {
        guard let mainConnection, let copySpaces else { return nil }
        return copySpaces(mainConnection(), 7, [window] as CFArray)?.takeRetainedValue() as? [Int]
    }

    // MARK: 포커스

    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let getPSN = load("GetProcessForPID", as: GetPSN.self)
    private static let setFront = load("_SLPSSetFrontProcessWithOptions", as: SetFront.self)
    private static let postRecord = load("SLPSPostEventRecordTo", as: PostRecord.self)

    /// 앱 전체가 아니라 창 하나만 앞으로 가져온다. 다른 Space의 창이면 그 Space로 이동한다.
    /// 이벤트 레코드 형식은 yabai(MIT)가 공개한 내용을 따랐다.
    static func bringToFront(pid: pid_t, window: CGWindowID) -> Bool {
        guard let getPSN, let setFront, let postRecord else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr, setFront(&psn, window, 0x200) == .success else { return false }
        var record = [UInt8](repeating: 0, count: 0xF8)
        record[0x04] = 0xF8
        record[0x3A] = 0x10
        withUnsafeBytes(of: window) { for (i, b) in $0.enumerated() { record[0x3C + i] = b } }
        for i in 0x20..<0x30 { record[i] = 0xFF }
        for phase: UInt8 in [0x01, 0x02] {
            record[0x08] = phase
            _ = postRecord(&psn, &record)
        }
        return true
    }

    // MARK: 시스템 단축키

    private typealias SetHotKey = @convention(c) (Int32, UInt16, UInt16, UInt32) -> CGError
    private typealias EnableHotKey = @convention(c) (Int32, Bool) -> CGError
    private static let setHotKey = load("CGSSetSymbolicHotKeyValue", as: SetHotKey.self)
    private static let enableHotKey = load("CGSSetSymbolicHotKeyEnabled", as: EnableHotKey.self)

    /// 시스템 단축키를 지금 로그인한 동안 바로 바꾼다. 저장은 하지 않으므로 설정 파일도 따로 고쳐야 한다.
    static func setSystemShortcut(_ id: Int32, enabled: Bool, character: UInt16, keyCode: UInt16, modifiers: UInt32) -> Bool {
        guard let setHotKey, let enableHotKey else { return false }
        return setHotKey(id, character, keyCode, modifiers) == .success && enableHotKey(id, enabled) == .success
    }

    static var missing: [String] {
        [("CGEventCopyIOHIDEvent", copyHIDEvent != nil), ("IOHIDEventGetSenderID", getSenderID != nil),
         ("_AXUIElementGetWindow", getWindow != nil), ("_AXUIElementCreateWithRemoteToken", createWithToken != nil),
         ("CGSMainConnectionID", mainConnection != nil), ("CGSCopySpacesForWindows", copySpaces != nil),
         ("GetProcessForPID", getPSN != nil), ("_SLPSSetFrontProcessWithOptions", setFront != nil),
         ("SLPSPostEventRecordTo", postRecord != nil), ("CGSSetSymbolicHotKeyValue", setHotKey != nil),
         ("CGSSetSymbolicHotKeyEnabled", enableHotKey != nil)].filter { !$0.1 }.map(\.0)
    }
}
