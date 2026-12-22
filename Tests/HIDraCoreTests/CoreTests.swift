import Foundation
import Testing
@testable import HIDraCore

private let opt = SwitcherModifier.option.flag
private let shift: UInt64 = 0x2_0000
private let cmd = SwitcherModifier.command.flag

@Suite struct KeyTests {
    @Test func usagesMatchHidutilValues() {
        #expect(Keys.named("right_command")?.usage == 0x7_0000_00E7)
        #expect(Keys.named("f18")?.usage == 0x7_0000_006D)
        #expect(Keys.named("f18")?.keyCode == 79)
        #expect(Keys.named("f12")?.usage == 0x7_0000_0045)
        #expect(Keys.named("0")?.usage == 0x7_0000_0027)
        #expect(Keys.named("z")?.usage == 0x7_0000_001D)
        #expect(Keys.named("fn")?.usage == 0xFF_0000_0003)
    }

    @Test func unknownUsageRoundTrips() {
        let key = Keys.withUsage(0xC_0000_00CD)
        #expect(Keys.named(key.name)?.usage == 0xC_0000_00CD)
        #expect(Keys.named("nonsense") == nil)
    }

    @Test func mappingsDropInvalidAndDuplicateSources() {
        var k = KeyboardConfig()
        k.tapHold = [.init(from: "caps_lock", hold: "right_control", tap: "escape")]
        k.mappings = [.init(from: "right_command", to: "f18"), .init(from: "right_command", to: "f19"),
                      .init(from: "caps_lock", to: "tab"), .init(from: "a", to: "a"), .init(from: "bogus", to: "a")]
        #expect(k.hidMappings == [.init(source: 0x7_0000_0039, destination: 0x7_0000_00E4),
                                  .init(source: 0x7_0000_00E7, destination: 0x7_0000_006D)])
        #expect(k.tapTable == [62: 53])
    }
}

@Suite struct ConfigTests {
    @Test func missingFieldsUseDefaults() throws {
        let c = try Config.decode(Data(#"{"mouse":{"devices":[{"vendorID":1,"productID":2,"reverseVertical":true}]}}"#.utf8))
        #expect(c.switcher.enabled && c.keyboard.enabled && c.mouse.enabled)
        #expect(c.mouse.devices[0].reverseVertical && c.mouse.devices[0].scrollSpeed == 1)
    }

    @Test func roundTrip() throws {
        var c = Config()
        c.keyboard.mappings = [.init(from: "right_command", to: "f18")]
        var d = DeviceRule(name: "M", vendorID: 1, productID: 2)
        d.buttons = ["3": .back]
        c.mouse.devices = [d]
        c.switcher.modifier = .command
        #expect(try Config.decode(c.encoded()) == c)
    }

    @Test func builtInDevicesMatchByName() {
        let r = DeviceRule(name: "Internal", vendorID: 0, productID: 0)
        #expect(r.matches(name: "Internal", vendorID: 0, productID: 0))
        #expect(!r.matches(name: "Other", vendorID: 0, productID: 0))
        #expect(DeviceRule(name: "Old name", vendorID: 1, productID: 2).matches(name: "Renamed", vendorID: 1, productID: 2))
    }
}

@Suite struct ScrollTests {
    @Test func reverseFlipsEveryUnit() {
        let d = ScrollDelta(line: 3, point: 30.5, fixed: 3.05).transformed(reverse: true, speed: 1)
        #expect(d == ScrollDelta(line: -3, point: -30.5, fixed: -3.05))
    }
    @Test func slowScrollNeverVanishes() {
        #expect(ScrollDelta(line: 1, point: 10, fixed: 1).transformed(reverse: false, speed: 0.2).line == 1)
        #expect(ScrollDelta(line: 1, point: 10, fixed: 1).transformed(reverse: true, speed: 0.2).line == -1)
        #expect(ScrollDelta(line: 0, point: 0.5, fixed: 0).transformed(reverse: true, speed: 0.2).line == 0)
    }
}

@Suite struct TapHoldTests {
    @Test func quickTapFires() {
        var m = TapHoldMachine(table: [62: 53])
        m.modifierDown(62, at: 0)
        #expect(m.modifierUp(62, at: 0.1) == 53)
    }
    @Test func holdOrComboDoesNot() {
        var m = TapHoldMachine(table: [62: 53])
        m.modifierDown(62, at: 0)
        #expect(m.modifierUp(62, at: 0.5) == nil)
        m.modifierDown(62, at: 1)
        m.otherInput()
        #expect(m.modifierUp(62, at: 1.1) == nil)
        m.modifierDown(62, at: 2)
        m.modifierDown(55, at: 2.05)
        #expect(m.modifierUp(55, at: 2.08) == nil)
        #expect(m.modifierUp(62, at: 2.1) == nil)
    }
}

@Suite struct SwitcherTests {
    @Test func openMoveCommit() {
        var m = SwitcherKeyMachine()
        #expect(m.keyDown(48, flags: opt) == .init(swallow: true, command: .open(reverse: false, sameApp: false)))
        #expect(m.keyUp(48).swallow)
        #expect(m.keyDown(48, flags: opt | shift).command == .move(-1))
        #expect(m.flagsChanged(opt | shift) == .init(swallow: false, command: nil))
        #expect(m.flagsChanged(0) == .init(swallow: false, command: .commit))
        #expect(!m.isActive)
        // 조합키를 Tab보다 먼저 뗀 경우에도 Tab의 keyUp은 앱에 새지 않는다
        #expect(m.keyUp(48).swallow)
        #expect(!m.keyUp(48).swallow)
    }
    @Test func ignoresOtherCombinations() {
        var m = SwitcherKeyMachine()
        #expect(!m.keyDown(48, flags: 0).swallow)
        #expect(!m.keyDown(48, flags: cmd).swallow)
        #expect(!m.keyDown(48, flags: opt | cmd).swallow)
        #expect(!m.keyDown(0, flags: opt).swallow)
        #expect(m.flagsChanged(0).command == nil)
    }
    @Test func escapeCancelsWithoutCommit() {
        var m = SwitcherKeyMachine()
        _ = m.keyDown(48, flags: opt)
        #expect(m.keyDown(53, flags: opt) == .init(swallow: true, command: .cancel))
        #expect(m.flagsChanged(0).command == nil)
    }
    @Test func typingIsSwallowedWhileOpen() {
        var m = SwitcherKeyMachine()
        _ = m.keyDown(48, flags: opt)
        #expect(m.keyDown(0, flags: opt) == .init(swallow: true, command: nil))
        #expect(m.keyDown(12, flags: opt).command == .quitApp)
        #expect(m.keyDown(12, flags: opt, isRepeat: true).command == nil)
    }
    @Test func sameAppShortcutCanBeDisabled() {
        var m = SwitcherKeyMachine()
        #expect(m.keyDown(50, flags: opt).command == .open(reverse: false, sameApp: true))
        var off = SwitcherKeyMachine(sameAppShortcut: false)
        #expect(!off.keyDown(50, flags: opt).swallow)
    }
    @Test func recentOrder() {
        var r = RecentOrder()
        r.bump(1); r.bump(2); r.bump(3); r.bump(1)
        #expect(r.sorted([9, 3, 1, 8]) == [1, 3, 9, 8])
        r.prune(keeping: [3])
        #expect(r.ids == [3])
    }
    @Test func selection() {
        #expect(Selection.initial(count: 5, firstIsCurrent: true, reverse: false) == 1)
        #expect(Selection.initial(count: 5, firstIsCurrent: false, reverse: false) == 0)
        #expect(Selection.initial(count: 1, firstIsCurrent: true, reverse: true) == 0)
        #expect(Selection.moved(0, by: -1, count: 3) == 2)
        #expect(Selection.moved(0, by: 1, count: 0) == 0)
        #expect(Selection.movedRow(1, by: 1, count: 3, columns: 8) == 2)
        #expect(Selection.movedRow(1, by: 1, count: 10, columns: 4) == 5)
        #expect(Selection.movedRow(7, by: 1, count: 10, columns: 4) == 9)
        #expect(Selection.movedRow(9, by: 1, count: 10, columns: 4) == 9)
        #expect(Selection.movedRow(2, by: -1, count: 10, columns: 4) == 2)
        #expect(Selection.preserved(old: [1, 2, 3], index: 1, new: [5, 1, 2]) == 2)
        #expect(Selection.preserved(old: [1, 2, 3], index: 2, new: [1, 2]) == 1)
    }
}

@Suite struct KeyHoldTests {
    private func replayed(_ n: KeyHold<Int>.Next) -> [Int]? { if case .replay(let e) = n { e } else { nil } }

    @Test func passesWhenIdle() {
        var h = KeyHold<Int>()
        #expect(h.key(1) == .pass)
    }
    @Test func keepsOrderEvenWhenKeysArriveDuringReplay() {
        var h = KeyHold<Int>()
        #expect(h.switchKeyDown() == .startSwitch)
        #expect(h.key(1) == .swallow && h.key(2) == .swallow)
        #expect(replayed(h.switchFinished()) == [1, 2])
        #expect(h.key(3) == .swallow) // 1, 2가 아직 돌아오지 않았다
        #expect(replayed(h.replayedKeyArrived()) == nil)
        #expect(replayed(h.replayedKeyArrived()) == [3])
        _ = h.replayedKeyArrived()
        #expect(h.isIdle && h.key(4) == .pass)
    }
    @Test func secondSwitchWaitsForKeysBeforeIt() {
        var h = KeyHold<Int>()
        _ = h.switchKeyDown(); _ = h.key(1)
        #expect(h.switchKeyDown() == .swallow)
        _ = h.key(2)
        #expect(replayed(h.switchFinished()) == [1])
        guard case .startSwitch = h.replayedKeyArrived() else { Issue.record("두 번째 전환이 시작돼야 한다"); return }
        #expect(replayed(h.switchFinished()) == [2])
    }
    @Test func abortLosesNothing() {
        var h = KeyHold<Int>()
        _ = h.switchKeyDown(); _ = h.key(1); _ = h.switchKeyDown(); _ = h.key(2)
        #expect(h.abort() == [1, 2])
        #expect(h.isIdle)
        #expect(replayed(h.switchFinished()) == nil)
    }
}

@Suite struct TraceTests {
    private let editor = AppIdentity(name: "Editor", bundleID: "com.vendor.Editor", nestedIDs: ["com.vendor.Editor.Helper", "org.sparkle.Updater"],
                                     groups: ["ABCDE12345.com.vendor.shared", "ABCDE12345.com.vendor.editor-only"])
    private let beta = AppIdentity(name: "Editor Beta", bundleID: "com.vendor.Editor.beta", nestedIDs: ["org.sparkle.Updater"],
                                   groups: ["ABCDE12345.com.vendor.shared"])
    private var matcher: TraceMatcher { TraceMatcher(app: editor, others: [editor, beta]) }

    @Test func exactIdentifiers() {
        for name in ["com.vendor.Editor", "com.vendor.editor.plist", "com.vendor.Editor.savedState", "com.vendor.Editor.Helper",
                     "group.com.vendor.Editor", "ABCDE12345.com.vendor.Editor", "com.vendor.Editor_2026-01-01.ips"] {
            #expect(matcher.match(name) == .certain, "\(name)")
        }
    }
    @Test func neverTakesAnotherAppsFiles() {
        for name in ["com.vendor.Editor.beta", "com.vendor.Editor.beta.plist", "com.vendor.EditorPro", "com.vendor", "com.vendor.Other",
                     "org.sparkle.Updater", "com.apple.finder.plist", "Editor Beta", "Vendor"] {
            #expect(matcher.match(name) == nil, "\(name)")
        }
    }
    @Test func sharedOrNameOnlyIsNotPreselected() {
        #expect(matcher.match("ABCDE12345.com.vendor.shared") == .uncertain("Editor Beta에서도 사용"))
        #expect(matcher.match("ABCDE12345.com.vendor.editor-only") == .certain)
        #expect(matcher.match("Editor") == .uncertain("이름이 같은 항목"))
        #expect(matcher.match("editor.log") == .uncertain("이름이 같은 항목"))
    }
    @Test func vendorFolders() {
        let chrome = AppIdentity(name: "Google Chrome", bundleID: "com.google.Chrome"), drive = AppIdentity(name: "Google Drive", bundleID: "com.google.drivefs")
        let m = TraceMatcher(app: chrome, others: [drive])
        #expect(m.isVendorFolder("Google") && !m.isVendorFolder("Chrome") && !m.isVendorFolder("com"))
        #expect(m.match("Google") == nil)
        #expect(m.matchInVendorFolder("Chrome") == .uncertain("제작사 폴더에서 찾은 항목"))
        #expect(m.matchInVendorFolder("Drive") == nil)
        #expect(m.matchInVendorFolder("RLZ") == nil)
    }
    @Test func vagueIdentifiersMatchNothing() {
        let m = TraceMatcher(app: AppIdentity(name: "X", bundleID: "a.b"), others: [])
        #expect(m.match("a.b.c") == nil)
        #expect(m.match("X") == nil)
        let short = TraceMatcher(app: AppIdentity(name: "Fig", bundleID: "com.figmaish"), others: [])
        #expect(short.match("com.figmaish") == .certain && short.match("com.figmaish.plist") == .certain)
        #expect(short.match("com.figmaish.otherapp") == nil)
        #expect(TraceMatcher(app: AppIdentity(name: "", bundleID: ""), others: []).match("anything") == nil)
    }
}

@Suite struct ReleaseTests {
    @Test func versionsCompareByNumber() {
        #expect(Version("0.10.0")! > Version("0.9.9")!)
        #expect(Version("v0.4.1")! == Version("0.4.1")!)
        #expect(Version("1.0")! == Version("1")!)
        #expect(Version("0.4.1")! > Version("0.4")!)
        #expect(Version("0.4.1")!.description == "0.4.1")
        for bad in ["", "v", "1..2", "1.2-beta", "abc", "-1", "1.２"] { #expect(Version(bad) == nil, "\(bad)") }
    }

    @Test func readsGithubResponse() {
        func json(_ tag: String, _ asset: String) -> Data {
            Data(#"{"tag_name":"\#(tag)","assets":[{"name":"\#(asset)","browser_download_url":"https://example.com/a.zip","size":1}]}"#.utf8)
        }
        let r = Release(github: json("v1.2.3", "HIDra.zip"))
        #expect(r == Release(version: Version("1.2.3")!, download: URL(string: "https://example.com/a.zip")!))
        #expect(Release(github: json("v1.2.3", "other.zip")) == nil)
        #expect(Release(github: json("nightly", "HIDra.zip")) == nil)
        #expect(Release(github: Data("<html>".utf8)) == nil)
    }
}
