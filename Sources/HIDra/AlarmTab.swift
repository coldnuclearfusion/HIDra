import HIDraCore
import SwiftUI
import UniformTypeIdentifiers

struct AlarmTab: View {
    @ObservedObject var controller: AppController
    @ObservedObject private var center: AlarmCenter
    @State private var expanded: String?
    @State private var silent = AlarmCenter.outputIsSilent

    init(controller: AppController, expanded: String? = nil) {
        self.controller = controller
        center = controller.alarms
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        Form {
            if silent {
                Section {
                    Label { Text("맥의 소리가 꺼져 있어 알람이 들리지 않습니다.") } icon: { Image(systemName: "speaker.slash.fill").foregroundStyle(.orange) }
                }
            }
            Section {
                ForEach(controller.config.alarm.sorted) { alarm in
                    AlarmRow(alarm: binding(alarm), center: center, expanded: Binding(get: { expanded == alarm.id }, set: { expanded = $0 ? alarm.id : nil })) {
                        controller.config.alarm.alarms.removeAll { $0.id == alarm.id }
                    } setEnabled: { controller.config.alarm.setEnabled($0, id: alarm.id) }
                }
                Button("알람 추가", systemImage: "plus") {
                    let alarm = Alarm(hour: 7, minute: 0)
                    controller.config.alarm.alarms.append(alarm)
                    withAnimation(.snappy(duration: 0.2)) { expanded = alarm.id }
                }
                .buttonStyle(.borderless)
                if let s = center.snoozed {
                    LabeledContent("\(s.until.formatted(date: .omitted, time: .shortened))에 다시 알림") { Button("취소") { center.cancelSnooze() } }
                }
            } footer: {
                note("HIDra가 실행 중이고 맥이 깨어 있어야 울립니다. ‘모두 일시정지’를 해도 알람은 울립니다.")
            }
            Section("소리") {
                LabeledContent("알람 음량") {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    Slider(value: $controller.config.alarm.volume, in: 0.05...1).frame(width: 180).accessibilityLabel("알람 음량")
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            Section("잠자기") {
                Toggle(isOn: $controller.config.alarm.keepAwake) {
                    Text("맥이 잠자기에 들어가지 않게 하기")
                    Text("켜 두는 동안 맥이 저절로 잠들지 않습니다. 화면은 꺼질 수 있습니다. 덮개를 닫거나 직접 잠자기를 선택하면 잠들어 알람이 울리지 않습니다.")
                }
            }
        }
        .task {
            while !Task.isCancelled {
                silent = AlarmCenter.outputIsSilent
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { center.stopPreview() }
    }

    /// 지운 직후 SwiftUI가 한 번 더 읽어도 크래시하지 않도록 번호가 아니라 id로 찾는다.
    private func binding(_ alarm: Alarm) -> Binding<Alarm> {
        Binding(get: { controller.config.alarm.alarms.first { $0.id == alarm.id } ?? alarm },
                set: { new in if let i = controller.config.alarm.alarms.firstIndex(where: { $0.id == alarm.id }) { controller.config.alarm.alarms[i] = new } })
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AlarmRow: View {
    @Binding var alarm: Alarm
    @ObservedObject var center: AlarmCenter
    @Binding var expanded: Bool
    let remove: () -> Void
    let setEnabled: (Bool) -> Void
    @State private var addError: String?

    var body: some View {
        HStack(spacing: 12) {
            Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alarm.timeText).font(.system(size: 24, weight: .medium)).monospacedDigit().foregroundStyle(alarm.enabled ? .primary : .secondary)
                        TimelineView(.everyMinute) { t in Text(summary(t.date)).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0)).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityValue(expanded ? "펼침" : "접힘")
            Toggle("\(alarm.timeText) 알람", isOn: Binding(get: { alarm.enabled }, set: setEnabled)).toggleStyle(.switch).labelsHidden()
        }
        .padding(.vertical, 4)
        if expanded {
            DatePicker("시간", selection: time, displayedComponents: .hourAndMinute)
            LabeledContent("반복") {
                HStack(spacing: 6) { ForEach(days, id: \.self, content: day) }
            }
            TextField("이름", text: $alarm.label, prompt: Text("알람"))
            LabeledContent("소리") {
                Picker("소리", selection: $alarm.sound) { sounds }.labelsHidden().fixedSize()
                Button { center.togglePreview(alarm.sound) } label: { Image(systemName: center.previewing == alarm.sound ? "stop.fill" : "play.fill").frame(width: 12) }
                    .help(center.previewing == alarm.sound ? "멈추기" : "미리 듣기").accessibilityLabel(center.previewing == alarm.sound ? "멈추기" : "미리 듣기")
                Button("음악 추가…", action: addSound)
            }
            .onChange(of: alarm.sound) { if center.previewing != nil { center.togglePreview(alarm.sound) } }
            if let addError { Label(addError, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
            Picker("다시 알림", selection: snooze) {
                Text("사용 안 함").tag(0)
                Divider()
                ForEach(Set([1, 3, 5, 7, 9, 10, 15, 20, 30, 45, 60] + [alarm.snoozeMinutes]).sorted(), id: \.self) { Text("\($0)분 뒤").tag($0) }
            }
            HStack {
                Button("알람 삭제", role: .destructive, action: remove).buttonStyle(.borderless).foregroundStyle(.red)
                Spacer()
                if !AlarmSounds.custom.isEmpty {
                    Button("추가한 음악 보기") { NSWorkspace.shared.open(AlarmSounds.folder) }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func summary(_ now: Date) -> String {
        var parts = [alarm.temporary ? "한 번 울리고 사라짐" : alarm.repeatLabel]
        if !alarm.label.isEmpty { parts.append(alarm.label) }
        if alarm.enabled, let next = alarm.next(after: now) {
            let minutes = Int((next.timeIntervalSince(now) / 60).rounded(.up)), (d, h, m) = (minutes / 1440, minutes / 60 % 24, minutes % 60)
            let left = d > 0 ? "\(d)일\(h > 0 ? " \(h)시간" : "")" : h > 0 ? "\(h)시간\(m > 0 ? " \(m)분" : "")" : "\(m)분"
            parts.append("\(left) 뒤")
        }
        return parts.joined(separator: " · ")
    }

    /// 시간을 고치는 것은 그 시간에 울리게 하려는 뜻이므로 꺼진 알람도 켠다.
    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: alarm.hour, minute: alarm.minute)) ?? .now }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            guard let h = c.hour, let m = c.minute, (h, m) != (alarm.hour, alarm.minute) else { return }
            var new = alarm
            (new.hour, new.minute, new.enabled) = (h, m, true)
            alarm = new
        })
    }

    /// 0은 사용 안 함. 껐다 켜도 쓰던 간격이 남도록 간격은 그대로 둔다.
    private var snooze: Binding<Int> {
        Binding(get: { alarm.snooze ? alarm.snoozeMinutes : 0 }, set: {
            var new = alarm
            new.snooze = $0 > 0
            if $0 > 0 { new.snoozeMinutes = $0 }
            alarm = new
        })
    }

    private var days: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }

    private func day(_ d: Int) -> some View {
        let on = alarm.weekdays.contains(d), names = Calendar.current.veryShortStandaloneWeekdaySymbols
        return Button { alarm.toggle(weekday: d) } label: {
            Text(names[d - 1]).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 26)
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.08)), in: .circle)
        }
        .buttonStyle(.plain).accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[d - 1]).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var sounds: some View {
        let custom = AlarmSounds.custom
        if !custom.isEmpty { Section("추가한 음악") { ForEach(custom) { Text($0.name).tag($0.id) } } }
        ForEach(AlarmSounds.system) { group in Section(group.id) { ForEach(group.sounds) { Text($0.name).tag($0.id) } } }
        if AlarmSounds.find(alarm.sound) == nil { Text("찾을 수 없는 소리").tag(alarm.sound) }
    }

    private func addSound() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.audio]
        open.message = "알람으로 쓸 음악 파일을 선택하세요."
        open.prompt = "추가"
        guard open.runModal() == .OK, let url = open.url else { return }
        do {
            alarm.sound = try AlarmSounds.add(url).id
            addError = nil
        } catch {
            Log.error("알람 음악 추가 실패")
            addError = "이 파일은 재생할 수 없습니다. Apple Music에서 받은 곡처럼 보호된 음악은 사용할 수 없습니다."
        }
    }
}
