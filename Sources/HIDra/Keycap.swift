import HIDraCore
import SwiftUI

/// 설정 화면에서 키를 나타내는 유일한 모양. 채움이나 음영 없이 얇은 테두리만 쓴다. 입체로 그리면 평평한 화면에서 그 부분만 떠 보인다.
struct Keycap: View {
    let label: String
    let small: Bool

    init(_ label: String, small: Bool = false) { (self.label, self.small) = (label, small) }

    var body: some View {
        Text(label)
            .font(.system(size: small ? 11 : 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, small ? 6 : 11)
            .frame(minWidth: small ? 22 : 34, minHeight: small ? 20 : 30)
            .overlay(RoundedRectangle(cornerRadius: small ? 5 : 7, style: .continuous).strokeBorder(.primary.opacity(0.2)))
            .contentShape(.rect)
            .fixedSize()
    }
}

/// 누르면 키를 고를 수 있는 키캡.
struct KeycapPicker: View {
    let title: String
    @Binding var selection: String
    var keys = Keys.all

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                if !keys.contains(where: { $0.name == selection }) { Text(label).tag(selection) }
                ForEach(keys, id: \.name) { Text($0.label).tag($0.name) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { Keycap(label) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("\(title) 바꾸기").accessibilityLabel("\(title): \(label)")
    }

    private var label: String { Keys.named(selection)?.label ?? selection }
}
