import SwiftUI

struct Compact: View {
    @ObservedObject var model: MonitorModel
    let expand: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var tint: Color { model.selected.color(dark) }
    var body: some View {
        VStack(spacing:8) {
            HStack(spacing:8) {
                Text("Rotor").font(.system(size:17,weight:.bold,design:.rounded))
                if let s=model.inspected {
                    Text(s.date.clockTime)
                        .monospacedDigit().foregroundStyle(.secondary)
                    Button("实时") { model.live() }.controlSize(.small)
                } else {
                    Text(Sample.chip).foregroundStyle(.secondary).font(.system(size:12,weight:.medium))
                }
                Spacer()
                MenuBarButton(model:model, size:24)
                AppearancePicker(selection: $model.appearance, size: 24)
                Button(action:expand) {
                    Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:24,height:24)
                }.buttonStyle(.plain).help("打开完整窗口").accessibilityLabel("打开完整窗口")
                Button { NSApp.terminate(nil) } label:{
                    Image(systemName:"power").frame(width:24,height:24)
                }.buttonStyle(.plain).help("退出 Rotor").accessibilityLabel("退出 Rotor")
            }.frame(height:24)
            StageArea(model:model,compact:true)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            VStack(spacing:5) {
                let keys=model.metrics
                let first=model.firstRowCount
                HStack(spacing:5) {
                    ForEach(keys.prefix(first)) { key in cell(key) }
                }
                HStack(spacing:5) {
                    ForEach(keys.dropFirst(first)) { key in cell(key) }
                }
            }
            VStack(spacing:3) {
                HStack(spacing:6) {
                    ActivityMonitorLink(title: model.selected == .memory ? "内存占用率" : model.title(model.selected))
                        .fontWeight(.semibold)
                    Spacer()
                    if model.selected == .memory, let s=model.current {
                        HStack(spacing:3) {
                            Image(systemName:"arrow.up").foregroundStyle(Metric.memory.color(dark))
                            Text("换入 "+s.speed(s.incoming))
                            Image(systemName:"arrow.down").foregroundStyle(Metric.power.color(dark))
                            Text("换出 "+s.speed(s.outgoing))
                        }.monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.74)
                    } else {
                        let window=model.timeline.filter { (model.timeline.last?.date ?? Date()).timeIntervalSince($0.date)<=model.span }
                        let peak=window.compactMap { $0[model.selected] }.max()
                        Text("峰值 "+model.selected.label(peak)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Button(model.span==60 ? "1 分钟" : "5 分钟") {
                        model.live()
                        model.span = model.span==60 ? 300 : 60
                    }.controlSize(.mini).help(model.span==60 ? "切到 5 分钟" : "切到 1 分钟")
                }.font(.system(size:11,weight:.medium))
                GeometryReader { geo in
                    Trace(samples:model.timeline,metric:model.selected,span:model.duration,selected:model.inspected,color:tint,compact:true)
                        .metricTrace(model.selected,reduceMotion:reduceMotion)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0).onChanged {
                            model.scrub(($0.location.x-4)/max(1,geo.size.width-8))
                        }).help("沿曲线拖动，回看当时的读数")
                }
            }.frame(height:53)
        }
        .padding(.horizontal,14).padding(.top,12).padding(.bottom,13)
        .frame(width:344,height:474)
        .background {
            Color(nsColor:.windowBackgroundColor).opacity(dark ? 0.53 : 0.63)
            RadialGradient(colors:[tint.opacity(dark ? 0.27 : 0.19),.clear],
                           center:UnitPoint(x:0.47,y:0.26),startRadius:0,endRadius:236)
                .metricTint(model.selected,reduceMotion:reduceMotion)
        }
    }
    private func cell(_ key:Metric) -> some View {
        let selected=model.selected==key, color=key.color(dark)
        let shape=RoundedRectangle(cornerRadius:14,style:.continuous)
        return Button {
            model.select(key)
        } label: {
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:4) {
                    Image(systemName:key.icon).foregroundStyle(color)
                    Text(model.title(key)).foregroundStyle(selected ? color : .secondary)
                }.font(.system(size:11,weight:.medium))
                Text(key.label(model.current?[key])).monospacedDigit()
                    .font(.system(size:16,weight:.semibold,design:.rounded))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal,10)
            .frame(maxWidth:.infinity,minHeight:54,maxHeight:54,alignment:.leading)
            .background {
                shape.fill(selected ? color.opacity(0.15) : Color.primary.opacity(0.043))
                shape.strokeBorder(selected ? color.opacity(0.57) : .white.opacity(dark ? 0.09 : 0.51),lineWidth:1)
            }.metricTint(model.selected,reduceMotion:reduceMotion)
            .contentShape(shape)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
