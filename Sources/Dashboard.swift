import SwiftUI

private extension View {
    func panel(_ dark: Bool, radius: CGFloat = 28) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius,style: .continuous)
        return self.background {
            shape.fill(LinearGradient(colors: [Color.white.opacity(dark ? 0.095 : 0.76),
                                                Color.white.opacity(dark ? 0.025 : 0.3)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(LinearGradient(colors:[.white.opacity(dark ? 0.23 : 0.94),
                .white.opacity(dark ? 0.055 : 0.44),.white.opacity(dark ? 0.115 : 0.8)],
                startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1))
        }
    }
}

private extension RotorAppearance {
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

struct AppearancePicker: View {
    @Binding var selection: RotorAppearance
    let size: CGFloat

    var body: some View {
        Menu {
            Picker("外观", selection: $selection) {
                ForEach(RotorAppearance.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: selection.icon)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(width: size, height: size)
        .contentShape(.circle)
        .accessibilityLabel("外观").accessibilityValue(selection.title)
        .help("外观（\(selection.title)）")
    }
}

struct Dashboard: View {
    @ObservedObject var model: MonitorModel
    let collapse:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var tint: Color { model.selected.color(dark) }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 14) {
                header
                HStack(spacing: 24) {
                    StageArea(model:model,compact:false)
                    VStack(spacing: 2) {
                        ForEach(model.metrics) { key in
                            MetricRow(model:model, metric:key)
                        }
                    }
                    .padding(9).frame(width: min(448,geo.size.width*0.415)).panel(dark)
                }
                Trend(model:model).frame(height:min(218,geo.size.height*0.264))
            }
            .padding(.horizontal,24).padding(.bottom,22)
            .background {
                ZStack {
                    LinearGradient(colors:dark ? [Color(red:0.09,green:0.12,blue:0.16),
                        Color(red:0.042,green:0.053,blue:0.084)] :
                        [Color(red:0.87,green:0.91,blue:0.948), Color(red:0.945,green:0.957,blue:0.968)],
                        startPoint:.topLeading,endPoint:.bottomTrailing)
                    RadialGradient(colors:[tint.opacity(dark ? 0.19 : 0.18),.clear],
                        center:UnitPoint(x:0.26,y:0.32),startRadius:22,endRadius:geo.size.width*0.48)
                        .metricTint(model.selected,reduceMotion:reduceMotion)
                    RadialGradient(colors:[Color.blue.opacity(dark ? 0.08 : 0.07),.clear],
                        center:UnitPoint(x:0.97,y:0.97),startRadius:0,endRadius:geo.size.width*0.43)
                }
            }
        }
        .frame(minWidth:824,minHeight:626)
        .ignoresSafeArea()
        .onExitCommand { if model.inspected != nil { model.live() } }
    }
    private var header: some View {
        HStack(spacing: model.inspected == nil ? 12 : 8) {
            Color.clear.frame(width:57,height:2)
            Text("Rotor").font(.system(size:19,weight:.bold,design:.rounded))
            Divider().frame(height:15)
            Text("\(Sample.chip)  ·  \(Int(Sample.capacity.rounded())) GiB")
                .foregroundStyle(.secondary).font(.system(size:13,weight:.medium))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            if let inspected=model.inspected {
                Image(systemName:"clock.arrow.circlepath")
                Text(inspected.date.clockTime)
                    .monospacedDigit()
                Button("返回实时") { model.live() }.buttonStyle(.glass).keyboardShortcut(.escape,modifiers:[])
            } else {
                HStack(spacing:7) {
                    Circle().fill(model.history.isEmpty ? .secondary : Color(red:0.19,green:0.8,blue:0.54))
                        .frame(width:7,height:7)
                    Text(model.history.isEmpty ? "读取中" : "实时").foregroundStyle(.secondary)
                }.font(.system(size:12,weight:.medium))
            }
            MenuBarButton(model:model, size:28)
                .glassEffect(.regular.interactive(), in: .circle)
            AppearancePicker(selection: $model.appearance, size: 28)
                .glassEffect(.regular.interactive(), in: .circle)
            Button(action:collapse) {
                Image(systemName:"arrow.down.right.and.arrow.up.left").frame(width:20,height:20)
            }.buttonStyle(.glass).buttonBorderShape(.circle)
            .help("收回菜单栏").accessibilityLabel("收回菜单栏")
            Button {
                model.pinned.toggle()
                NSApp.windows.first { $0.identifier?.rawValue == "Rotor" }?.level = model.pinned ? .floating : .normal
            } label: {
                Image(systemName:model.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(model.pinned ? tint : .primary)
                    .frame(width:20,height:20)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle)
            .help(model.pinned ? "取消置顶" : "窗口置顶")
            .accessibilityLabel(model.pinned ? "取消置顶" : "窗口置顶")
        }.frame(height:46).padding(.top,4)
    }
}

private struct MetricRow: View {
    @ObservedObject var model: MonitorModel
    let metric: Metric
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var over = false
    var body: some View {
        let dark = scheme == .dark
        let color = metric.color(dark)
        let active = model.selected == metric
        let value = model.current?[metric]
        let shape = RoundedRectangle(cornerRadius:20,style:.continuous)
        Button { model.select(metric) } label: {
            HStack(spacing:12) {
                Image(systemName:metric.icon)
                    .font(.system(size:19,weight:.medium)).foregroundStyle(color)
                    .frame(width:26)
                VStack(alignment:.leading,spacing:3) {
                    Text(model.title(metric)).font(.system(size:12,weight:.medium))
                        .foregroundStyle(active ? color : .secondary)
                    HStack(alignment:.firstTextBaseline,spacing:metric.unit=="%" ? 2 : 5) {
                        Text(metric.string(value)).font(.system(size:24,weight:.semibold,design:.rounded)).monospacedDigit()
                        if value != nil {
                            Text(metric.unit).font(.system(size:13,weight:.medium,design:.rounded)).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength:0)
                Trace(samples:model.timeline,metric:metric,span:model.duration,selected:model.inspected,
                      color:color,compact:true).frame(maxWidth:144,maxHeight:33)
            }
            .padding(.horizontal,16)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .background {
                if active {
                    shape.fill(LinearGradient(colors:[color.opacity(dark ? 0.20 : 0.14),
                        color.opacity(dark ? 0.08 : 0.045)],startPoint:.leading,endPoint:.trailing))
                        .overlay(shape.strokeBorder(color.opacity(dark ? 0.39 : 0.28),lineWidth:1))
                } else if over {
                    shape.fill(Color.primary.opacity(0.05))
                }
            }
            .metricTint(model.selected,reduceMotion:reduceMotion)
            .contentShape(shape)
        }.buttonStyle(.plain).onHover { over=$0 }
            .keyboardShortcut(KeyEquivalent(Character(String((model.metrics.firstIndex(of:metric) ?? metric.id)+1))),modifiers:[.command])
            .accessibilityLabel(model.title(metric)).accessibilityValue(value == nil ? "未读到" : metric.label(value))
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(value == nil ? "未读到\(model.title(metric))数据" : "查看\(model.title(metric))趋势")
    }
}

struct Trace: View {
    let samples: [Sample], metric: Metric, span: TimeInterval, selected: Sample?, color: Color, compact: Bool
    var body: some View {
        Canvas { ctx,size in
            let w = size.width-8, h = size.height-10
            guard let end = samples.last?.date, w > 0, h>0 else { return }
            let slice = samples.filter { end.timeIntervalSince($0.date)<=span }

            let bounds=ChartScale(slice,metric)
            let base=bounds.lower, width=bounds.upper-base
            let padding=0.0
            func x(_ s: Sample) -> CGFloat { 4+w*(1-end.timeIntervalSince(s.date)/span) }
            func y(_ v: Double) -> CGFloat { 5+h*(1-(v-base+padding)/(width+2*padding)) }
            if !compact {
                for i in 0...2 {
                    let yy = CGFloat(i)*h/2+5
                    var line=Path()
                    line.move(to: CGPoint(x:4,y:yy)); line.addLine(to:CGPoint(x:w+4,y:yy))
                    ctx.stroke(line,with:.color(.secondary.opacity(0.22)),style:StrokeStyle(lineWidth:0.8,dash:[3,5]))
                }
            }
            var path=Path(), first: CGPoint?, last: CGPoint?
            func paint() {
                guard let first, let last else { return }
                var fill=path
                fill.addLine(to:CGPoint(x:last.x,y:h+6)); fill.addLine(to:CGPoint(x:first.x,y:h+6)); fill.closeSubpath()
                ctx.fill(fill,with:.linearGradient(Gradient(colors:[color.opacity(compact ? 0.17 : 0.29),color.opacity(0.004)]),
                    startPoint:.zero,endPoint:CGPoint(x:0,y:h+5)))
                ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:compact ? 1.55 : 2.0,lineCap:.round,lineJoin:.round))
            }
            for item in slice {
                guard let value = item[metric] else {
                    paint(); path=Path(); first=nil; last=nil; continue
                }
                let pt=CGPoint(x:x(item),y:y(value))
                if first == nil { first=pt; path.move(to:pt) }
                else { path.addLine(to:pt) }
                last=pt
            }
            paint()
            if let item = selected ?? samples.last {
                let xx=x(item)
                if selected != nil {
                    var bar=Path()
                    bar.move(to:CGPoint(x:xx,y:0));bar.addLine(to:CGPoint(x:xx,y:h+10))
                    ctx.stroke(bar,with:.color(color.opacity(0.61)),lineWidth:1)
                }
                if let value=item[metric] {
                    let radius:CGFloat=compact ? 2.35 : 3.65
                    ctx.fill(Path(ellipseIn:CGRect(x:xx-radius,y:y(value)-radius,width:radius*2,height:radius*2)),with:.color(color))
                }
            }
        }.accessibilityHidden(true)
    }
}

struct ActivityMonitorLink: View {
    let title: String
    @State private var hovering = false
    @FocusState private var focused: Bool
    @State private var unavailable = false

    var body: some View {
        Button {
            let workspace = NSWorkspace.shared
            guard let url = workspace.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor"),
                  workspace.open(url) else {
                unavailable = true
                return
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: "arrow.up.right").imageScale(.small)
                    .opacity(hovering || focused ? 1 : 0)
            }
            .foregroundStyle(hovering || focused ? Color.accentColor : .primary)
            .frame(minHeight: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize().focused($focused)
        .pointerStyle(.link).onHover { hovering = $0 }
        .accessibilityLabel("\(title)，打开活动监视器")
        .help("打开活动监视器")
        .alert("无法打开活动监视器", isPresented: $unavailable) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请在访达的“应用程序”中打开“实用工具”，再打开“活动监视器”。")
        }
    }
}

private struct Trend: View {
    @ObservedObject var model: MonitorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private var key: Metric { model.selected }
    private var detail: String { model.current?.secondary(key) ?? "" }
    private func tick(_ end:Date,_ seconds:Double)->String {
        if model.inspected != nil { return end.addingTimeInterval(-seconds).clockTime }
        if seconds==0 { return "现在" }
        let n=Int(seconds.rounded())
        if n<60 { return "\(n) 秒前" }
        return n%60==0 ? "\(n/60) 分钟前" : "\(n/60) 分 \(n%60) 秒前"
    }
    var body: some View {
        let dark=scheme == .dark, tint=key.color(dark)
        let span=model.duration, samples=model.timeline, end=samples.last?.date ?? Date()
        let bounds=ChartScale(samples.filter { end.timeIntervalSince($0.date)<=span },key)
        VStack(spacing:8) {
            HStack(alignment:.center,spacing:13) {
                ActivityMonitorLink(title: model.title(key)).font(.system(size:16,weight:.semibold))
                if key != .power {
                    Text(detail).foregroundStyle(.secondary).font(.system(size:12)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength:2)
                if key != .memory {
                    Text("平均  \(key.label(bounds.mean))     峰值  \(key.label(bounds.peak))")
                        .monospacedDigit().foregroundStyle(.secondary).font(.system(size:12,weight:.medium))
                }
                Picker("时间范围",selection:Binding(get:{model.span},set:{ model.live(); model.span=$0 })) {
                    Text("1 分钟").tag(60.0)
                    Text("5 分钟").tag(300.0)
                }.pickerStyle(.segmented).labelsHidden().frame(width:139)
            }
            HStack(spacing:8) {
                VStack(alignment:.trailing) {
                    Text(key.string(bounds.upper))
                    Spacer()
                    Text(key.string(bounds.lower))
                }.monospacedDigit().font(.system(size:11)).foregroundStyle(.secondary)
                GeometryReader { geo in
                Trace(samples:samples,metric:key,span:span,selected:model.inspected,color:tint,compact:false)
                    .metricTrace(key,reduceMotion:reduceMotion)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { value in
                        model.scrub((value.location.x-4)/max(1,geo.size.width-8))
                    })
                    .help("沿曲线拖动，回看当时的读数")
                }
            }
            HStack {
                if span>1 { Text(tick(end,span)) }
                Spacer()
                if span>3 { Text(tick(end,span/2)) }
                Spacer()
                Text(tick(end,0))
            }.foregroundStyle(.secondary).font(.system(size:11,weight:.medium)).monospacedDigit()
        }.padding(.vertical,16).padding(.horizontal,22).panel(dark)
    }
}
