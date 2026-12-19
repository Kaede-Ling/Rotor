import SwiftUI

struct MenuBarButton: View {
    let model: MonitorModel
    let size: CGFloat

    var body: some View {
        Button { model.onCustomizeMenuBar?() } label: {
            Image(systemName:"menubar.rectangle")
                .frame(width:size, height:size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help("自定义菜单栏").accessibilityLabel("自定义菜单栏")
    }
}

struct MenuBarSettings: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var selected: [Metric] { model.menuBar.selected(in:model.metrics) }

    var body: some View {
        VStack(spacing:14) {
            if let sample = model.history.last {
                let content = model.menuBar.content(for:sample, available:model.metrics)
                HStack(spacing:6) {
                    if let icon = content.icon {
                        Image(systemName:icon).font(.system(size:15)).accessibilityHidden(true)
                    }
                    if !content.title.isEmpty {
                        Text(content.title).font(.system(size:12,weight:.medium)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth:.infinity, minHeight:46)
                .background(.regularMaterial, in:RoundedRectangle(cornerRadius:14))
                .accessibilityElement(children:.combine)
                .accessibilityLabel("菜单栏预览")
                .accessibilityValue(content.title.isEmpty ? "仅图标" : content.title)
            }
            let keys = selected + model.metrics.filter { !selected.contains($0) }
            VStack(spacing:0) {
                ForEach(keys) { key in
                    if key != keys.first { Divider() }
                    row(key)
                }
            }
            .padding(.horizontal,14)
            .background(.background.opacity(0.6),in:RoundedRectangle(cornerRadius:16))
            .animation(reduceMotion ? nil : .easeInOut(duration:0.16),value:keys)
            HStack {
                Toggle("显示图标", isOn:Binding(
                    get:{ selected.isEmpty || model.menuBar.showsIcon },
                    set:{ model.menuBar.showsIcon = $0 }
                )).disabled(selected.isEmpty)
                Spacer()
                Button("恢复默认") { model.menuBar = MenuBarLayout() }
                    .disabled(model.menuBar == MenuBarLayout())
            }
            .padding(.horizontal,4)
        }
        .padding(18)
        .frame(width:392)
        .background {
            LinearGradient(colors:[Color.blue.opacity(0.12),Color.teal.opacity(0.045),.clear],
                           startPoint:.topLeading,endPoint:.bottomTrailing)
        }
    }

    private func row(_ key: Metric) -> some View {
        let sample = model.history.last
        let name = sample?.title(key) ?? key.name
        let index = selected.firstIndex(of:key)
        return HStack(spacing:10) {
            Toggle(isOn:Binding(get:{ selected.contains(key) },
                                set:{ model.menuBar.set(key, visible:$0, in:model.metrics) })) {
                HStack(spacing:8) {
                    Image(systemName:key.icon).foregroundStyle(key.color(scheme == .dark))
                        .frame(width:18).accessibilityHidden(true)
                    Text(name)
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
            Text(key.label(sample?[key])).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing:2) {
                if let index, selected.count > 1 {
                    moveButton(key, name:name, up:true).disabled(index == 0)
                    moveButton(key, name:name, up:false).disabled(index == selected.count-1)
                }
            }.frame(width:54)
        }
        .frame(height:39)
    }

    private func moveButton(_ key: Metric, name: String, up: Bool) -> some View {
        let action = (up ? "上移" : "下移") + (key == .cpu || key == .gpu ? " " : "") + name
        return Button {
            model.menuBar.move(key, by:up ? -1 : 1, in:model.metrics)
        } label: {
            Image(systemName:up ? "chevron.up" : "chevron.down")
                .font(.system(size:11,weight:.semibold))
                .frame(width:24,height:24).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(action).accessibilityLabel(action)
    }
}
