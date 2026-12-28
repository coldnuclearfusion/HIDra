import HIDraCore
import SwiftUI

@MainActor
final class UninstallerModel: ObservableObject {
    @Published var apps: [InstalledApp] = []
    @Published var query = ""
    @Published var selection: InstalledApp? { didSet { if selection != oldValue { scan() } } }
    @Published var traces: [Trace] = []
    @Published var checked = Set<URL>()
    @Published var busy = false
    @Published var outcome: Uninstaller.Outcome?
    private var scanTask: Task<Void, Never>?

    var filtered: [InstalledApp] {
        query.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.identity.bundleID.localizedCaseInsensitiveContains(query)
                || $0.url.lastPathComponent.localizedCaseInsensitiveContains(query)
        }
    }
    var chosen: [Trace] { traces.filter { checked.contains($0.url) } }

    func load() async {
        apps = await Task.detached { Uninstaller.installedApps() }.value
        if let s = selection, !apps.contains(s) { selection = nil }
    }

    private func scan() {
        scanTask?.cancel()
        traces = []
        checked = []
        guard let app = selection else { return }
        outcome = nil
        busy = true
        scanTask = Task {
            let found = await Task.detached { [apps] in Uninstaller.traces(of: app, among: apps) }.value
            guard !Task.isCancelled else { return }
            show(found)
        }
    }

    func show(_ found: [Trace]) {
        scanTask?.cancel()
        traces = found
        checked = Set(found.filter { $0.caution == nil }.map(\.url))
        busy = false
    }

    func remove() {
        guard let app = selection, !busy else { return }
        busy = true
        Task {
            let result = await Uninstaller.remove(app, chosen)
            busy = false
            if result.stillRunning || result.cancelled { outcome = result; return }
            await load()
            if apps.contains(app) { scan() } else { selection = nil }
            outcome = result
        }
    }

    func undo() {
        guard let done = outcome, !busy else { return }
        busy = true
        Task {
            let failed = await Uninstaller.restore(done)
            busy = false
            guard let failed else { return } // 암호 창에서 취소하면 되돌리기 버튼을 남겨 둔다
            outcome = nil
            Log.info("앱 삭제 되돌리기: 실패 \(failed)개")
            await load()
        }
    }
}

struct UninstallerTab: View {
    @StateObject private var model: UninstallerModel
    @State private var confirming = false

    init(model: UninstallerModel? = nil) { _model = StateObject(wrappedValue: model ?? UninstallerModel()) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("앱 이름 검색", text: $model.query).textFieldStyle(.roundedBorder).padding(10)
                List(model.filtered, selection: $model.selection) { app in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 24, height: 24)
                        Text(app.name).lineLimit(1)
                    }
                    .tag(app)
                }
            }
            .frame(width: 220)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if model.apps.isEmpty { await model.load() } }
    }

    @ViewBuilder private var detail: some View {
        VStack(spacing: 0) {
            if let outcome = model.outcome { OutcomeView(outcome: outcome) { model.undo() }.padding(12) }
            if let app = model.selection {
                List {
                    section("앱과 관련 파일", model.traces.filter { $0.caution == nil })
                    section("다른 앱의 파일일 수 있어 확인이 필요한 항목", model.traces.filter { $0.caution != nil })
                }
                Divider()
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text("\(model.chosen.count)개 · \(format(model.chosen.reduce(0) { $0 + ($1.size ?? 0) }))").foregroundStyle(.secondary)
                    Spacer()
                    Button("휴지통으로 이동…", role: .destructive) { confirming = true }
                        .disabled(model.busy || model.chosen.isEmpty)
                }
                .padding(12)
                .confirmationDialog("‘\(app.name)’ 및 관련 파일 \(model.chosen.count)개를 휴지통으로 옮길까요?", isPresented: $confirming) {
                    Button("휴지통으로 이동", role: .destructive) { model.remove() }
                } message: {
                    Text("실행 중인 앱은 먼저 종료되고, 앱에 허용한 권한도 초기화됩니다. 휴지통을 비우기 전에는 파일을 되돌릴 수 있습니다." + (model.chosen.contains(where: \.needsAdmin) ? " 관리자 암호가 필요합니다." : ""))
                }
            } else if model.outcome == nil {
                ContentUnavailableView("삭제할 앱을 선택하세요", systemImage: "trash", description: Text("앱을 지워도 남는 설정, 캐시, 로그 파일까지 찾아 함께 휴지통으로 옮깁니다."))
            } else { Spacer() }
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [Trace]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { t in
                    Toggle(isOn: Binding(get: { model.checked.contains(t.url) },
                                         set: { if $0 { model.checked.insert(t.url) } else { model.checked.remove(t.url) } })) {
                        TraceRow(trace: t)
                    }
                    .contextMenu { Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([t.url]) } }
                }
            }
        }
    }
}

private func format(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

private struct TraceRow: View {
    let trace: Trace
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(trace.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text((trace.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath + (trace.caution.map { " · \($0)" } ?? "") + (trace.needsAdmin ? " · 관리자 암호 필요" : ""))
                    .font(.caption).foregroundStyle(trace.caution == nil ? Color.secondary : .orange).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(trace.size.map(format) ?? "보호됨").font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct OutcomeView: View {
    let outcome: Uninstaller.Outcome
    let undo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if outcome.stillRunning {
                Label("앱이 종료되지 않아 삭제하지 않았습니다. 저장하지 않은 작업이 있는지 확인한 뒤 다시 시도해 주세요.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else if outcome.cancelled {
                Label("관리자 암호를 입력하지 않아 삭제하지 않았습니다.", systemImage: "xmark.circle.fill").foregroundStyle(.secondary)
            } else {
                HStack {
                    if outcome.moved.isEmpty { Label("삭제하지 못했습니다.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } else { Label("\(outcome.moved.count)개를 휴지통으로 옮겼습니다.", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Spacer()
                    if !outcome.moved.isEmpty { Button("되돌리기", action: undo) }
                }
                ForEach(outcome.failed, id: \.url) { f in
                    Text("옮기지 못함: \((f.url.path as NSString).abbreviatingWithTildeInPath) — \(f.reason)").font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
                if !outcome.failed.isEmpty {
                    Text("시스템 설정 → 개인정보 보호 및 보안 → 앱 관리에서 HIDra를 허용하거나, Finder에서 직접 옮겨 주세요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
