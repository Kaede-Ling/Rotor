import SwiftUI

extension Metric {
    var action: String { ["拆开", "查看探头", "查看分项", "按簇查看", "按簇查看", "查看交换"][id] }
    var closeAction: String { self == .temperature ? "返回芯片" : self == .power ? "返回总表" : self == .memory ? "返回概览" : "合拢" }
    var closeIcon: String { self == .temperature || self == .memory || self == .power ? "chevron.backward" : "square.3.layers.3d.bottom.filled" }
    var openIcon: String { self == .temperature ? "square.grid.3x3" : self == .power ? "chart.bar.fill" : self == .memory ? "arrow.up.arrow.down" : "square.3.layers.3d" }
    var sceneLabel: String { ["风扇", "芯片分区最高温", "整机功耗表", "CPU 核心", "GPU 簇", "统一内存与 SSD"][id] }
}

extension Sample {
    func gib(_ d:Double?, digits:Int=1) -> String {
        d.map { String(format:"%.*f GiB", digits, $0) } ?? "—"
    }
    func speed(_ d:Double?) -> String {
        guard let d else { return "—" }
        if d>0 && d<1 { return String(format:"%.1f KiB/s",d*1024) }
        return String(format:"%.1f MiB/s",d)
    }
    func summary(_ key:Metric) -> String {
        switch key {
        case .fan:
            if fans.count>1 { return fans.enumerated().map { "风扇 \($0.offset+1)  "+Metric.fan.label($0.element) }.joined(separator:"   ") }
            return limit.map { "上限  "+key.label($0) } ?? ""
        case .power, .temperature: return ""
        case .cpu:
            let groups=topology.cpu
            guard !groups.isEmpty else { return cores.isEmpty ? "" : "\(cores.count) 核" }
            var seen=Set<String>()
            return groups.compactMap { c in
                guard seen.insert(c.name).inserted else { return nil }
                return "\(groups.filter { $0.name==c.name }.flatMap(\.ids).count) 个\(c.name)"
            }.joined(separator:"   ")
        case .gpu:
            if topology.gpu.isEmpty { return topology.gpuCores>0 ? "\(topology.gpuCores) 核" : "GPU 总占用  "+Metric.gpu.label(self[.gpu]) }
            let sizes=topology.gpu.map(\.nonzeroBitCount)
            return "\(sizes.count) 簇   " + (Set(sizes).count==1 ? "每簇 \(sizes[0]) 核" : sizes.map{String($0)}.joined(separator:" + ")+" 核")
        case .memory: return "内存  \(gib(used))    交换  \(gib(swap,digits:2))"
        }
    }
    func groupName(_ group: Cluster) -> String {
        let peers=topology.cpu.filter { $0.name==group.name }
        let suffix=peers.count>1 ? " "+String((peers.firstIndex(of:group) ?? 0)+1) : ""
        return group.name+"簇"+suffix
    }
    func secondary(_ key: Metric) -> String {
        switch key {
        case .fan: return summary(key)
        case .temperature:
            return hottest.map { "最高温探头  \($0.name)" } ?? ""
        case .power: return ""
        case .cpu:
            guard let id=busiest else { return "" }
            guard let cluster=topology.cpu.first(where:{$0.ids.contains(id)}),
                  let idx=cluster.ids.firstIndex(of:id) else { return "" }
            return "最忙  \(groupName(cluster)) · 第 \(idx+1) 核  \(key.label(Double(cores[id])*100))"
        case .gpu: return "GPU 总占用  \(key.label(self[key]))    分块  \(key.label(tiler))    渲染  \(key.label(renderer))"
        case .memory: return "压缩  \(gib(compressed))    换入  \(speed(incoming))    换出  \(speed(outgoing))"
        }
    }
}

// Follow the actual grid, including the uneven rows on fanless Macs.
extension MonitorModel {
    var firstRowCount:Int { max(1,metrics.count/2) }
    func entryOffset(compact:Bool) -> CGSize {
        guard let previous=rotation.previous, let from=metrics.firstIndex(of:previous),
              let to=metrics.firstIndex(of:selected) else { return .zero }
        if !compact { return CGSize(width:0,height:to>from ? 26:-26) }
        let first=firstRowCount
        func center(_ index:Int)->CGPoint {
            let upper=index<first
            let column=upper ? index:index-first
            return CGPoint(x:(CGFloat(column)+0.5)/CGFloat(upper ? first:metrics.count-first),y:upper ? 0:1)
        }
        let start=center(from), end=center(to)
        let x=(end.x-start.x)*3, y=end.y-start.y
        let length=max(1,hypot(x,y))
        return CGSize(width:20*x/length,height:16*y/length)
    }
}

extension View {
    func metricTint(_ key:Metric,reduceMotion:Bool)->some View {
        animation(reduceMotion ? nil:.easeInOut(duration:0.22),value:key)
    }
    func metricTrace(_ key:Metric,reduceMotion:Bool)->some View {
        // The axes have changed units. Clear the previous line before the new one becomes prominent.
        let change=AnyTransition.asymmetric(insertion:.opacity,removal:.opacity.animation(.easeOut(duration:0.09)))
        return ZStack { self.id(key).transition(reduceMotion ? .identity:change) }
            .animation(reduceMotion ? nil:.easeInOut(duration:0.16),value:key)
    }
}

struct StageArea: View {
    @ObservedObject var model: MonitorModel
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var key: Metric { model.selected }
    private var action:String {
        if let s=model.current {
            if key == .cpu && s.topology.cpu.isEmpty { return "查看核心" }
            if key == .gpu && s.topology.gpu.isEmpty { return "查看负载" }
            if key == .power && PowerMix(model.timeline,at:s).parts.isEmpty { return "查看统计" }
        }
        return key.action
    }
    private var transition:AnyTransition {
        if reduceMotion { return .identity }
        let enter=AnyTransition.offset(model.entryOffset(compact:compact)).combined(with:.opacity)
        return .asymmetric(insertion:enter,removal:.opacity.animation(.easeOut(duration:0.14)))
    }

    var body: some View {
        VStack(spacing:compact ? 3 : 5) {
            ZStack {
                picture
                    .id(model.rotation.id)
                    .transition(transition)
            }
            .animation(reduceMotion ? nil:.timingCurve(0.32,0.05,0.17,1,duration:0.24),value:model.rotation.id)
            .clipped()
            if key == .fan && model.adjustingFan {
                FanPanel(model:model,control:model.fanControl,compact:compact)
                    .transition(.move(edge:.bottom).combined(with:.opacity))
            } else { controls }
        }
        .animation(reduceMotion ? nil:.smooth(duration:0.25),value:model.adjustingFan)
        .animation(nil,value:key)
    }

    private var picture: some View {
        VStack(spacing:compact ? 3 : 5) {
            StagePicture(model:model,rotation:model.rotation,compact:compact,key:key,sample:model.current,
                         progress:model.exploded ? 1 : 0)
                .animation(reduceMotion ? nil : .smooth(duration:0.46),value:model.exploded)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .clipped()
            if let s=model.current,
               (compact && (key == .cpu || key == .gpu || key == .memory)) || (key == .fan && s.fanCount>1) {
                let grouped = (key == .gpu && !s.topology.gpu.isEmpty) || (key == .cpu && !s.topology.cpu.isEmpty)
                Text(model.exploded && grouped ? s.secondary(key) : s.summary(key))
                    .font(.system(size:12,weight:.medium)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.74)
                    .frame(height:key == .memory && model.exploded ? 0:17)
                    .opacity(key == .memory && model.exploded ? 0 : 1)
                    .animation(reduceMotion ? nil : .smooth(duration:0.46),value:model.exploded)
            }
        }
    }
    private var controls: some View {
        HStack(spacing:9) {
            if key == .fan && !reduceMotion {
                Button {
                    model.slow.toggle()
                } label: {
                    Label(model.slow ? "慢放 1/120" : "原速",systemImage:model.slow ? "slowmo" : "speedometer")
                        .frame(minWidth:compact ? 79 : 90)
                }
                .help(model.slow ? "按实测转速播放" : "以实测转速的 1/120 慢放")
                .disabled(model.inspected != nil || model.current?[.fan] == nil)
            } else if !compact, let s=model.current,
                      key == .cpu || key == .gpu || (key == .memory && !model.exploded) {
                Text(s.summary(key)).font(.system(size:13,weight:.medium))
                    .monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }

            if key == .fan,model.history.last?.fanState != nil || model.fanControl.running {
                FanButton(model:model,control:model.fanControl)
            }
            Button { model.toggleDetail() } label: {
                Label(model.exploded ? key.closeAction : action,
                      systemImage:model.exploded ? key.closeIcon : key.openIcon)
                    .contentTransition(.opacity)
                    .metricTint(key,reduceMotion:reduceMotion)
            }.keyboardShortcut(.space,modifiers:[])
        }
        .buttonStyle(.glass).controlSize(compact ? .regular : .large)
        .font(.system(size:compact ? 12 : 13,weight:.medium))
        .frame(height:compact ? 30 : 42)
    }


}

// One interpolation drives both the persistent Metal surface and its native labels.
private struct StagePicture: View, Animatable {
    let model:MonitorModel
    let rotation:ModelRotation
    let compact:Bool
    let key:Metric
    let sample:Sample?
    var progress:Double
    var animatableData:Double { get {progress} set {progress=newValue} }
    @Environment(\.colorScheme) private var scheme
    private var reveal:Double { min(1,max(0,(progress-0.50)*2)) }
    private var hint:String {
        if model.exploded { return key == .fan ? "拖动旋转，轻点合拢" : key.closeAction }
        return "拖动旋转，轻点查看详情"
    }
    var body:some View {
        ZStack {
            Instrument(model:model,rotation:rotation,split:Float(progress))
                .accessibilityLabel(key.sceneLabel)
                .help(hint)
                .opacity(useList ? 1-reveal : 1)
            if let s=sample {
                switch key {
                case .temperature:
                    MeterReadout(rotation:rotation,key:key,sample:s,compact:compact,progress:progress)
                        .allowsHitTesting(false)
                    if progress>0 {
                        ProbeDetails(sample:s,compact:compact,progress:progress)
                            .scaleEffect(0.72+0.28*progress)
                            .opacity(min(1,max(0,(progress-0.24)/0.64)))
                            .contentShape(Rectangle())
                            .onTapGesture { if model.rotation === rotation { model.toggleDetail() } }
                            .allowsHitTesting(model.exploded)
                    }
                case .memory:
                    exchange(s).opacity(reveal)
                        .offset(x:(1-reveal)*(compact ? -18:-30))
                        .allowsHitTesting(false)
                case .power:
                    MeterReadout(rotation:rotation,key:key,sample:s,compact:compact,progress:progress)
                        .allowsHitTesting(false)
                    if progress>0 {
                        PowerPanel(sample:s,timeline:model.timeline,compact:compact)
                            .opacity(reveal).scaleEffect(x:1,y:0.82+0.18*progress)
                            .allowsHitTesting(false)
                    }
                case .cpu,.gpu:
                    if useList {
                        if progress>0 {
                            CoreList(s:s,cpu:key == .cpu,compact:compact)
                                .opacity(reveal).scaleEffect(0.8+0.2*progress)
                                .contentShape(Rectangle()).onTapGesture { if model.rotation === rotation { model.toggleDetail() } }
                        }
                    } else if progress>0 {
                        annotation(s).opacity(max(0,progress*5-4)).allowsHitTesting(false)
                    }
                    if (key == .cpu ? s.topology.cpu.isEmpty || s.topology.cpu.count>8 : s.topology.gpu.isEmpty || s.topology.gpu.count>8) {
                        Text(key.label(s[key])).font(.system(size:compact ? 24:38,weight:.semibold,design:.rounded))
                            .monospacedDigit().foregroundStyle(.white)
                            .opacity(max(0,1-progress*4)).allowsHitTesting(false)
                    }
                case .fan: EmptyView()
                }
            }
        }
    }
    private var useList:Bool {
        guard let s=sample else { return false }
        if key == .gpu { return s.topology.gpu.isEmpty || s.topology.gpu.count>(compact ? 3 : 4) || s.topology.slots>12 }
        if key == .cpu { return s.topology.cpu.isEmpty || s.topology.cpu.count>4 || s.topology.cpu.contains { $0.ids.count>6 } }
        return false
    }

    private func exchange(_ s:Sample)->some View {
        GeometryReader { geo in
            let w=geo.size.width,h=geo.size.height
            let unit=min(w*0.49/1.82,h/2.065)
            let width=w*0.46
            let x=w*0.767
            VStack(alignment:.leading,spacing:compact ? 4:7) {
                Label("统一内存",systemImage:"memorychip").foregroundStyle(Metric.memory.color(scheme == .dark))
                Text(s.used.map { String(format:"%.1f / %.0f GiB",$0,Sample.capacity) } ?? "—")
                    .font(.system(size:compact ? 16:21,weight:.semibold,design:.rounded))
                HStack(spacing:4) {
                    Circle().fill(Color(red:0.61,green:0.41,blue:0.96)).frame(width:6,height:6)
                    Text("已压缩 "+s.gib(s.compressed)).foregroundStyle(.secondary)
                }
            }.frame(width:width,alignment:.leading).position(x:x,y:h/2-unit*0.48)
            Divider().frame(width:width).position(x:x,y:h/2+unit*0.07)
            VStack(alignment:.leading,spacing:compact ? 4:7) {
                Label("SSD 交换空间",systemImage:"internaldrive").foregroundStyle(Metric.power.color(scheme == .dark))
                Text("已用 "+s.gib(s.swap,digits:2))
                    .font(.system(size:compact ? 16:21,weight:.semibold,design:.rounded))
                Text("已分配 "+s.gib(s.swapTotal)).foregroundStyle(.secondary)
            }.frame(width:width,alignment:.leading).position(x:x,y:h/2+unit*0.6)
        }
        .monospacedDigit().font(.system(size:compact ? 12:14,weight:.medium))
        .lineLimit(1).minimumScaleFactor(0.72)
    }
    @ViewBuilder private func annotation(_ sample:Sample) -> some View {
        switch key {
        case .cpu, .gpu:
            GeometryReader { geo in
                let size=min(geo.size.height,geo.size.width)/2.21
                let center=CGPoint(x:geo.size.width/2,y:geo.size.height/2)
                let isCPU=key == .cpu
                let groups=isCPU ? sample.topology.cpu.count : sample.topology.gpu.count
                let dy=1.88/CGFloat(max(1,groups))
                ForEach(0..<min(8,groups),id:\.self) { g in
                    let y=center.y+(CGFloat(g)-CGFloat(groups-1)*0.5)*dy*size
                    let h=dy*0.412
                    let n=isCPU ? sample.topology.cpu[g].ids.count : sample.topology.slots
                    let rows=isCPU ? 1 : 2
                    let cols=max(1,(n+rows-1)/rows)
                    let title=clusterTitle(sample,g,isCPU)
                    Text(title).font(.system(size:compact ? 10 : 13,weight:.semibold)).foregroundStyle(.white)
                        .position(x:center.x,y:y-(h-0.086)*size)
                    ForEach(0..<n,id:\.self) { k in
                        let x=center.x+((CGFloat(k%cols)+0.5)/CGFloat(cols)-0.5)*1.84*size
                        let off=((CGFloat(k/cols)+0.5)/CGFloat(rows)-0.5)*(2*h-0.173)
                        Text(coreTitle(sample,g,k,isCPU))
                            .font(.system(size:compact ? 10 : 14,weight:.bold,design:.rounded))
                            .monospacedDigit().foregroundStyle(.white).shadow(color:.black,radius:2)
                            .position(x:x,y:y+(0.054+off)*size)
                    }
                }
            }
        default: EmptyView()
        }
    }
    private func clusterTitle(_ s:Sample,_ g:Int,_ cpu:Bool) -> String {
        if cpu {
            let group=s.topology.cpu[g]
            return "\(s.groupName(group))  ·  \(Metric.cpu.label(group.usage(s.cores)))"
        }
        return "GPU 簇 \(g+1)  ·  启用 \(s.topology.gpu[g].nonzeroBitCount) 核"
    }
    private func coreTitle(_ s:Sample,_ group:Int,_ i:Int,_ cpu:Bool) -> String {
        if cpu {
            let index=s.topology.cpu[group].ids[i]
            guard s.cores.indices.contains(index),s.cores[index]>=0 else { return "—" }
            return Metric.cpu.label(Double(s.cores[index])*100)
        }
        let mask=s.topology.gpu[group]
        return mask & (1<<i) == 0 ? "×" : String(i+1)
    }
}

private struct ProbeDetails: View {
    let sample:Sample
    let compact:Bool
    let progress:CGFloat
    var body: some View {
        VStack(spacing:compact ? 7 : 14) {
            HStack(spacing:compact ? 10 : 19) {
                Bank(name:"CPU",probes:sample.cpuProbes,peak:sample.cpuPeak,compact:compact)
                    .offset(x:(1-progress)*(compact ? 40:70))
                Bank(name:"GPU",probes:sample.gpuProbes,peak:sample.gpuPeak,compact:compact)
                    .offset(x:(progress-1)*(compact ? 40:70))
            }
            HStack(spacing:7) {
                Text("25 °C")
                Capsule().fill(LinearGradient(colors:Bank.colors,startPoint:.leading,endPoint:.trailing))
                    .frame(height:5)
                Text("105 °C")
            }.font(.system(size:compact ? 10 : 12,weight:.medium)).foregroundStyle(.secondary)
        }.padding(.horizontal,compact ? 1 : 8).padding(.vertical,compact ? 5 : 12)
    }

    private struct Bank: View {
        let name:String
        let probes:[Probe]
        let peak:Probe?
        let compact:Bool
        @State private var hover:UInt32?
        @State private var picked:UInt32?
        static func swatch(_ rgb:SIMD3<Float>) -> Color {
            Color(red:Double(rgb.x),green:Double(rgb.y),blue:Double(rgb.z))
        }
        static let colors = ThermalPalette.stops.map(swatch)
        private var focus:Probe? {
            if let id=hover ?? picked,let probe=probes.first(where:{$0.key==id}) { return probe }
            return peak
        }
        private func temperature(_ t:Float) -> Color {
            guard t.isFinite else { return .secondary.opacity(0.2) }
            return Self.swatch(ThermalPalette.color(t))
        }
        private func label(_ probe:Probe?) -> String {
            Metric.temperature.label(probe.map { Double($0.value) })
        }
        var body: some View {
            let active=focus
            VStack(alignment:.leading,spacing:compact ? 4 : 8) {
                HStack {
                    Text(name).fontWeight(.bold)
                    Spacer()
                    Text("\(probes.filter { $0.value.isFinite }.count) 项读数").foregroundStyle(.secondary)
                }
                HStack(spacing:3) {
                    Text(hover == nil && picked == nil ? "最高" : picked != nil && picked==active?.key ? "锁定" : "查看")
                        .font(.system(size:compact ? 10 : 12)).foregroundStyle(.secondary)
                    Text(active?.name ?? "—").monospaced()
                    Spacer()
                    Text(label(active)).monospacedDigit().fontWeight(.semibold)
                }.lineLimit(1).minimumScaleFactor(0.81)
                GeometryReader { geo in
                    let columns=max(1,Int(ceil(sqrt(Double(probes.count)))))
                    let rows=max(1,(probes.count+columns-1)/columns)
                    let dw=geo.size.width/CGFloat(columns),dh=geo.size.height/CGFloat(rows)
                    ForEach(Array(probes.enumerated()),id:\.element.key) { index,probe in
                        let selected=active?.key==probe.key
                        let shape=RoundedRectangle(cornerRadius:compact ? 4 : 6)
                        shape.fill(temperature(probe.value).gradient)
                        .overlay(shape.strokeBorder(selected ? Color.primary : .clear,lineWidth:1.6))
                        .padding(1.4).contentShape(Rectangle())
                        .contextMenu {
                            Button(picked==probe.key ? "取消锁定" : "锁定 "+probe.name) {
                                picked=picked==probe.key ? nil : probe.key
                            }
                        }
                        .frame(width:dw,height:dh)
                        .onHover { over in
                            if over { hover=probe.key }
                            else if hover==probe.key { hover=nil }
                        }
                        .accessibilityLabel("\(name) 探头 \(probe.name)").accessibilityValue(label(probe))
                        .position(x:(CGFloat(index%columns)+0.5)*dw,y:(CGFloat(index/columns)+0.5)*dh)
                    }
                }.help("移入查看温度，单击返回芯片，右击锁定探头")
            }
            .font(.system(size:compact ? 12 : 15))
            .padding(compact ? 9 : 13)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:compact ? 15 : 20))
        }
    }
}

private struct PowerPanel:View {
    let sample:Sample
    let timeline:[Sample]
    let compact:Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private static let tones:[Color]=[
        .init(red:0.34,green:0.79,blue:1),.init(red:0.78,green:0.61,blue:1),
        .init(red:0.26,green:0.92,blue:0.76),.init(red:1,green:0.64,blue:0.28),
        .init(red:0.73,green:0.76,blue:0.8)
    ]
    var body:some View {
        let mix=PowerMix(timeline,at:sample)
        GeometryReader { geo in
            let w=geo.size.width*0.805, h=min(geo.size.width,geo.size.height)*0.746
            VStack(spacing:0) {
                HStack(alignment:.firstTextBaseline) {
                    Text("近 5 秒均值").foregroundStyle(.white.opacity(0.78))
                    Text(Metric.power.label(mix.total))
                        .font(.system(size:compact ? 19:25,weight:.semibold,design:.rounded))
                        .foregroundStyle(Color(red:1,green:0.73,blue:0.36))
                    Spacer(minLength:2)
                    Text(mix.balanced ? "估算占比" : "")
                        .foregroundStyle(.white.opacity(0.72)).font(.system(size:compact ? 10:13))
                }
                Spacer(minLength:3)
                if mix.balanced,let total=mix.total {
                    HStack(spacing:0) {
                        ForEach(mix.parts) { p in
                            Rectangle().fill(Self.tones[p.id].gradient).frame(width:w*p.watts/total)
                        }
                    }
                    .frame(width:w,height:compact ? 7:11)
                    .clipShape(Capsule())
                    .animation(reduced ? nil:.easeInOut(duration:0.35),value:mix.total)
                } else { Divider().overlay(Color.white.opacity(0.26)) }
                Spacer(minLength:4)
                if mix.parts.isEmpty {
                    let recent=timeline.filter { (0...5).contains(sample.date.timeIntervalSince($0.date)) }.compactMap { $0[.power] }
                    ForEach(["当前","最低","峰值"].indices,id:\.self) { i in
                        HStack {
                            Text(["当前","最低","峰值"][i])
                            Spacer()
                            Text(Metric.power.label([sample[.power],recent.min(),recent.max()][i]))
                        }.frame(maxHeight:.infinity)
                    }
                } else {
                    ForEach(mix.parts) { part in
                        HStack(spacing:compact ? 6:10) {
                            Circle().fill(Self.tones[part.id]).frame(width:8,height:8)
                            Text(part.name)
                            Spacer(minLength:1)
                            Text(Metric.power.label(part.watts)).fontWeight(.semibold)
                            if mix.balanced {
                                let percent=mix.percentages[part.id] ?? 0
                                Text("\(percent)%")
                                    .foregroundStyle(Self.tones[part.id])
                                    .frame(width:compact ? 49:65,alignment:.trailing)
                            }
                        }.frame(maxHeight:.infinity)
                    }
                }
            }.font(.system(size:compact ? 12:16,weight:.medium,design:.rounded))
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                .frame(width:w,height:h)
                .position(x:geo.size.width/2,y:geo.size.height/2)
        }
    }
}

// A dense or unverifiable topology should not force microscopic chip labels.
private struct CoreList:View {
    let s:Sample
    let cpu:Bool
    let compact:Bool
    var body:some View {
        let groups=cpu ? s.topology.cpu.count:s.topology.gpu.count
        VStack(spacing:4) {
            if !cpu && groups==0 {
                ForEach(0..<3,id:\.self) { i in
                    let value=[s[.gpu],s.tiler,s.renderer][i]
                    VStack(spacing:4) {
                        HStack {
                            Text(["GPU 总占用","分块","渲染"][i])
                            Spacer()
                            Text(Metric.gpu.label(value))
                        }
                        ProgressView(value:value ?? 0,total:100).tint(.purple)
                    }.frame(maxHeight:.infinity)
                }
            } else if cpu && groups==0 {
                let cols=Array(repeating:GridItem(.flexible(),spacing:2),count:s.cores.count>30 ? 8:5)
                LazyVGrid(columns:cols,spacing:3) {
                    ForEach(s.cores.indices,id:\.self) { i in
                        Text(s.cores[i]<0 ? "—":Metric.cpu.label(Double(s.cores[i])*100))
                            .frame(maxWidth:.infinity).padding(.vertical,2)
                            .background(.blue.opacity(0.1+Double(max(0,s.cores[i]))*0.5),in:RoundedRectangle(cornerRadius:4))
                            .help("逻辑核心 \(i+1)")
                    }
                }
            } else {
                ForEach(0..<groups,id:\.self) { i in
                    HStack(spacing:4) {
                        if cpu {
                            let bank=s.topology.cpu[i]
                            Text(s.groupName(bank)).frame(width:compact ? 78:104,alignment:.leading)
                            ForEach(bank.ids,id:\.self) { id in
                                let used=s.cores.indices.contains(id) ? s.cores[id] : -1
                                Text(used<0 ? "—":Metric.cpu.label(Double(used)*100))
                                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                                    .background((bank.superCore ? Color.orange : bank.name=="能效核" ? .green:.blue)
                                        .opacity(0.10+Double(max(0,used))*0.5),in:RoundedRectangle(cornerRadius:5))
                            }
                        } else {
                            let mask=s.topology.gpu[i]
                            Text("簇 \(i+1) · \(mask.nonzeroBitCount) 核")
                                .frame(width:compact ? 70:93,alignment:.leading)
                            ForEach(0..<s.topology.slots,id:\.self) { j in
                                RoundedRectangle(cornerRadius:3)
                                    .fill(.purple.opacity(mask & (1<<j)==0 ? 0.1:0.8))
                            }
                        }
                    }.frame(maxHeight:.infinity)
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.60).monospacedDigit()
            .font(.system(size:compact ? 11:14,weight:.medium))
            .padding(9).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
    }
}

private struct MeterReadout:View {
    @ObservedObject var rotation:ModelRotation
    let key:Metric
    let sample:Sample
    let compact:Bool
    let progress:Double

    var body:some View {
        let pose=rotation.angles.visible(key,split:Float(progress))
        let caption=Double(pose.captionOpacity)
        GeometryReader { geo in
            let w=geo.size.width,h=geo.size.height
            let aspect=Float(w/max(1,h))
            let unit=min(w,h)/2.21
            if key == .temperature && pose.faceOpacity>0 {
                let scale=ModelPose.meterScale(aspect:aspect,chip:true,split:Float(progress))
                let width=unit*CGFloat(ModelPose.meterSpan(aspect)*0.82*0.785*cos(pose.yaw)*scale)
                ForEach(0..<2,id:\.self) { i in
                    let peak=i==0 ? sample.cpuPeak:sample.gpuPeak
                    let center=pose.labelCenter(i==0 ? -1:1,aspect:aspect,split:Float(progress))
                    VStack(spacing:compact ? 0:2) {
                        Text(i==0 ? "CPU 最高":"GPU 最高")
                            .font(.system(size:compact ? 11:15,weight:.semibold,design:.rounded))
                            .foregroundStyle(.white.opacity(0.77))
                        Text(label(peak))
                            .font(.system(size:compact ? 15:24,weight:.bold,design:.rounded))
                            .foregroundStyle(.white).monospacedDigit()
                    }
                    .lineLimit(1).minimumScaleFactor(0.62)
                    .frame(width:max(1,width))
                    .position(x:w/2+CGFloat(center.x)*unit,y:h/2-CGFloat(center.y)*unit)
                }.opacity(Double(pose.faceOpacity))
            }
            if caption>0 {
                HStack(spacing:compact ? 12:18) {
                    if key == .temperature {
                        Text("CPU  "+label(sample.cpuPeak))
                        Text("GPU  "+label(sample.gpuPeak))
                    } else {
                        Label(Metric.power.label(sample[.power]),systemImage:"bolt.fill")
                    }
                }
                .font(.system(size:compact ? 12:16,weight:.semibold,design:.rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal,12)
                .frame(height:min(unit*0.22,compact ? 20:28))
                .background(.regularMaterial,in:Capsule())
                .position(x:w/2,y:h/2+unit*(key == .temperature ? 0.97:0.91))
                .opacity(caption)
            }
        }
        .opacity(max(0,1-progress*3))
    }
    private func label(_ p:Probe?) -> String {
        Metric.temperature.label(p.map { Double($0.value) })
    }
}

private struct FanButton:View {
    @ObservedObject var model:MonitorModel
    @ObservedObject var control:FanControl
    var body:some View {
        Button { control.prepareSelection(); model.adjustingFan=true } label: {
            Label(control.running ? "调速中":"调速",systemImage:"slider.horizontal.3")
        }
        .disabled(model.inspected != nil && !control.running)
        .help(model.inspected != nil ? "返回实时后可调节风扇":"调节实际转速")
    }
}

private struct FanPanel:View {
    @ObservedObject var model:MonitorModel
    @ObservedObject var control:FanControl
    let compact:Bool
    private var current:Sample? { model.history.last }

    private var componentIssue:String? {
        if control.running || rotorServiceAvailable() { return nil }
        if FileManager.default.fileExists(atPath:"/Library/LaunchDaemons/local.kaede.Rotor.Fan.plist") {
            return "组件未启动，请在系统设置中检查 Rotor 后台项目"
        }
        return "首次调速请安装随附的 RotorFan.pkg"
    }

    private var message:String {
        switch control.phase {
        case .connecting: return "正在连接调速组件"
        case .adjusting: return "正在核对实测转速"
        case .restoring: return "正在恢复自动调速"
        case .notice(let text): return text
        case .manual: return "手动"
        case .automatic: return "系统自动"
        }
    }
    var body:some View {
        VStack(spacing:compact ? 4:7) {
            if let sample=current,let status=sample.fanState {
                let range=status.range
                let rpm=control.selection ?? control.target ?? status.snapped(sample[.fan] ?? 0)
                let blocked=control.unavailable(sample) ?? componentIssue
                let editable=blocked==nil && !control.busy && model.inspected==nil
                HStack {
                    Text("目标 \(String(rpm)) RPM").fontWeight(.semibold)
                    Spacer()
                    Text((model.inspected == nil ? "实测 ":"当前实测 ")+sample.fans.map { Metric.fan.string($0) }.joined(separator:" / ")+" RPM")
                        .foregroundStyle(.secondary)
                }.monospacedDigit()
                HStack(spacing:8) {
                    Text(String(range.lowerBound))
                    Slider(value:Binding(get:{ Double(rpm) },set:{ control.selection=status.snapped($0) }),
                           in:Double(range.lowerBound)...Double(range.upperBound))
                        .accessibilityLabel("目标风扇转速").accessibilityValue("\(String(rpm)) RPM")
                        .accessibilityAdjustableAction { direction in
                            control.selection=status.snapped(Double(rpm+(direction == .increment ? 50:-50)))
                        }
                        .disabled(!editable)
                    Text(String(range.upperBound))
                }.monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing:8) {
                    Button("返回") { model.adjustingFan=false }
                    if control.running && control.phase != .connecting {
                        Button("恢复自动") { control.restore() }.disabled(control.phase == .restoring)
                    }
                    Spacer()
                    if control.phase == .connecting {
                        Button("取消") { control.restore() }
                    } else {
                        Button("应用") { control.apply(rpm) }
                            .buttonStyle(.glassProminent)
                            .disabled(!editable || rpm==control.target)
                    }
                }.buttonStyle(.glass)
                Text(statusMessage(sample,blocked:blocked))
                    .font(.system(size:compact ? 11:12))
                    .foregroundStyle(.secondary)
            } else {
                Text("暂时无法读取风扇")
                HStack {
                    Button("返回") { model.adjustingFan=false }
                    if control.running { Button("恢复自动") { control.restore() } }
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.76)
        .font(.system(size:compact ? 12:14))
        .controlSize(compact ? .regular : .large)
        .frame(maxWidth:compact ? 316:416)
        .disabled(model.selected != .fan || !model.adjustingFan)
    }
    private func statusMessage(_ sample:Sample,blocked:String?)->String {
        if case .notice=control.phase { return message }
        if model.inspected != nil { return "正在回看，返回实时后可调速" }
        if let blocked { return blocked }
        switch control.phase {
        case .automatic:
            if sample.fanState?.diagnostic != nil { return "应用后，Rotor 会临时接管两枚风扇的散热控制" }
            return sample.fanCount>1 ? "\(sample.fanCount) 枚风扇同步调速":"系统自动"
        case .adjusting where sample.fanState?.needsHandoff==true: return "正在等待系统交出风扇控制权"
        case .manual: return "手动 "+String(control.target ?? 0)+" RPM · 退出或休眠时恢复自动"
        default: return message
        }
    }
}
