import Foundation
import Darwin
import Combine

enum Metric: Int, CaseIterable, Identifiable, Codable {
    case fan, temperature, power, cpu, gpu, memory
    var id: Int { rawValue }
    var name: String { ["风扇", "芯片最高温", "整机功耗", "CPU", "GPU", "内存"][id] }
    var icon: String { ["fanblades.fill", "thermometer.medium", "bolt.fill", "cpu", "square.3.layers.3d", "memorychip"][id] }
    var unit: String { ["RPM", "°C", "W", "%", "%", "%"][id] }
    var scene: Int { id }
    func string(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: self == .temperature || self == .power ? "%.1f" : "%.0f", value)
    }
    func label(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return string(value) + (unit == "%" ? "" : " ") + unit
    }
}

struct Sample: Identifiable {
    let date: Date
    var id: Date { date }
    let values: [Double?]
    let cores: [Float]
    let topology: Topology
    let probes: [Probe]
    let renderer, tiler, swapTotal: Double?
    let fans, componentWatts: [Double?]
    let fanCount:Int
    let fanState:FanState?
    var available:[Metric] {
        Metric.allCases.filter { key in
            switch key {
            case .fan: return fanCount>0
            case .temperature: return !probes.isEmpty
            case .power,.gpu: return self[key] != nil
            case .cpu,.memory: return true
            }
        }
    }
    func title(_ metric:Metric)->String {
        metric == .fan && fanCount>1 ? "最快风扇" : metric.name
    }
    var busiest: Int? { cores.indices.filter { cores[$0]>=0 }.max { cores[$0]<cores[$1] } }
    var cpuProbes: [Probe] { probes.filter { $0.cpu } }
    var gpuProbes: [Probe] { probes.filter { !$0.cpu } }
    var cpuPeak: Probe? { cpuProbes.filter { $0.value.isFinite }.max { $0.value < $1.value } }
    var gpuPeak: Probe? { gpuProbes.filter { $0.value.isFinite }.max { $0.value < $1.value } }
    var hottest: Probe? { probes.filter { $0.value.isFinite }.max { $0.value < $1.value } }
    let used, compressed, swap, incoming, outgoing, limit: Double?
    subscript(key: Metric) -> Double? { values[key.id] }
    static let capacity = Double(ProcessInfo.processInfo.physicalMemory) / 1073741824
    static let chip: String = {
        var bytes = [CChar](repeating: 0, count: 128)
        var n = bytes.count
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &n, nil, 0) == 0 else { return "Mac" }
        return bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }()
    init(_ now: Reading, last: Reading?, interval: Double, date: Date, topology: Topology) {
        self.date = date
        func valid(_ n: Double) -> Double? { n.isFinite ? n : nil }
        self.topology=topology
        renderer=valid(now.renderer)
        tiler=valid(now.tiler)
        probes = withUnsafeBytes(of:now.keys) { keys in
            withUnsafeBytes(of:now.temperatures) { readings in
                (0..<min(Int(now.probes),256)).map { i in
                    Probe(key:keys.bindMemory(to:UInt32.self)[i],value:readings.bindMemory(to:Float.self)[i])
                }
            }
        }
        let previous = (interval > 0 && interval <= 5) ? last : nil
        fanCount=Int(now.fanCount)
        fans=withUnsafeBytes(of:now.fans) { raw in
            raw.bindMemory(to:Double.self).prefix(max(0,Int(now.fanCount))).map(valid)
        }
        fanState=FanState(now)
        func counters(_ r:Reading) -> [Double] {
            withUnsafeBytes(of:r.joules) { Array($0.bindMemory(to:Double.self)) }
        }
        if let previous {
            componentWatts=zip(counters(now),counters(previous)).map { a,b in
                let v=(a-b)/interval
                return v>=0 && v<2000 ? v:nil
            }
        } else { componentWatts=Array(repeating:nil,count:4) }
        used = valid(now.used)
        compressed = valid(now.compressed)
        swap = valid(now.swap)
        swapTotal = valid(now.swapTotal)
        limit = valid(now.limit)
        func rate(_ a: UInt64, _ b: UInt64?) -> Double? {
            guard let b, a >= b, now.vmValid, previous?.vmValid == true else { return nil }
            return Double(a - b) / interval * Double(vm_page_size) / 1048576
        }
        incoming = rate(now.swapIn, previous?.swapIn)
        outgoing = rate(now.swapOut, previous?.swapOut)
        var busyTotal = 0.0, ticksTotal = 0.0
        var fractions = [Float]()
        if let previous, now.count == previous.count {
            func ticks<T>(_ t: T) -> [UInt32] {
                withUnsafeBytes(of: t) { Array($0.bindMemory(to: UInt32.self).prefix(Int(now.count))) }
            }
            let busy = ticks(now.busy), oldBusy = ticks(previous.busy)
            let ticksNow = ticks(now.total), ticksOld = ticks(previous.total)
            for i in busy.indices {
                let b = Double(busy[i] &- oldBusy[i]), t = Double(ticksNow[i] &- ticksOld[i])
                if b <= t && t > 0 {
                    fractions.append(Float(b/t))
                    busyTotal += b
                    ticksTotal += t
                } else {
                    fractions.append(-1)
                }
            }
        }
        cores = fractions
        values = [valid(now.rpm), valid(now.hottest), valid(now.watts),
                  ticksTotal > 0 ? 100 * busyTotal/ticksTotal : nil, valid(now.gpu),
                  used.map { min(100, $0 * 100 / Self.capacity) }]
    }
}

final class Sampler: @unchecked Sendable {
    private lazy var topology = Topology.discover(card:monitorGPU(connection))
    private var connection: OpaquePointer?
    private var started = false
    private var previous: Reading?
    private var timestamp = 0.0
    private var lastDate: Date?
    deinit { monitorClose(connection) }

    // Called from the serial sampling queue only.
    func next() -> Sample {
        if !started { connection = monitorOpen(); started = true }
        var current = Reading()
        monitorRead(connection, &current)
        let now = Date(), time = ProcessInfo.processInfo.systemUptime
        let fresh = lastDate.map { (0...5).contains(now.timeIntervalSince($0)) } ?? false
        defer { previous = current; timestamp = time; lastDate = now }
        return Sample(current, last: fresh ? previous : nil, interval: time - timestamp, date: now, topology: topology)
    }
}

// The same angles drive both windows. Publishing separately keeps a drag
// from invalidating charts or the rest of the monitoring panel.
struct ModelAngles:Equatable {
    var overview:ModelPose
    var fanLayers:ModelPose = ModelPose.fanStart.openedFan
    init(_ key:Metric) {
        switch key {
        case .fan: overview = .fanStart
        case .cpu: overview = ModelPose(yaw:-0.32,pitch:0.53)
        case .gpu: overview = ModelPose(yaw:0.27,pitch:0.51)
        case .memory: overview = ModelPose(yaw:-0.19,pitch:0.34)
        case .power,.temperature: overview = ModelPose()
        }
    }
    mutating func drag(_ key:Metric,dx:Float,dy:Float,expanded:Bool) {
        if expanded {
            if key == .fan { fanLayers=fanLayers.dragged(dx:dx,dy:dy,openFan:true) }
            return
        }
        let board=key == .cpu || key == .gpu || key == .memory
        overview=overview.dragged(dx:dx,dy:dy,board:board)
        if key == .fan { fanLayers=overview.openedFan }
    }
    func visible(_ key:Metric,split:Float) -> ModelPose {
        switch key {
        case .fan: return overview.toward(fanLayers,amount:split)
        case .power,.temperature: return overview.displayed(split:split)
        case .cpu,.gpu,.memory: return overview.toward(ModelPose(),amount:split)
        }
    }
}

// A departing model keeps its own pose until its transition finishes.
@MainActor final class ModelRotation: ObservableObject, Identifiable {
    let metric:Metric
    let previous:Metric?
    @Published var angles:ModelAngles
    init(_ metric:Metric, from previous:Metric? = nil) {
        self.metric=metric
        self.previous=previous
        angles=ModelAngles(metric)
    }
}

enum RotorAppearance: String, CaseIterable {
    case system, light, dark

    static let defaultsKey = "RotorAppearance"
    static var saved: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
    }
}

struct MenuBarLayout: Codable, Equatable {
    var showsIcon: Bool
    private(set) var readings: [Metric]
    private var automaticCPU: Bool

    init(showsIcon: Bool = true, readings: [Metric]? = nil) {
        self.showsIcon = showsIcon
        // CPU stands in for the two default sensors only until one is discovered.
        self.readings = readings ?? [.power,.temperature,.cpu]
        automaticCPU = readings == nil
    }

    private static let key = "RotorMenuBar"
    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        guard layout.readings.count == Set(layout.readings).count else { return Self() }
        return layout
    }
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
    func selected(in available: [Metric]) -> [Metric] {
        let hideCPU = automaticCPU && (available.contains(.power) || available.contains(.temperature))
        return readings.filter { available.contains($0) && !(hideCPU && $0 == .cpu) }
    }
    mutating func set(_ metric: Metric, visible: Bool, in available: [Metric]) {
        guard available.contains(metric), selected(in:available).contains(metric) != visible else { return }
        readings.removeAll { $0 == metric }
        if visible { readings.append(metric) }
        if metric == .cpu { automaticCPU = false }
        if automaticCPU && !readings.contains(.power) && !readings.contains(.temperature) {
            readings.removeAll { $0 == .cpu }
            automaticCPU = false
        }
        if readings.isEmpty { showsIcon = true }
    }
    mutating func move(_ metric: Metric, by offset: Int, in available: [Metric]) {
        // A sensor may not have reported yet. Swap only the visible slots in the saved order.
        let keys = selected(in:available)
        guard let index = keys.firstIndex(of:metric), keys.indices.contains(index + offset),
              let from = readings.firstIndex(of:metric),
              let to = readings.firstIndex(of:keys[index + offset]) else { return }
        readings.swapAt(from,to)
    }

    func content(for sample: Sample, available: [Metric]) -> (icon: String?, title: String) {
        let keys = selected(in: available)
        let icon = available.contains(.fan) ? Metric.fan.icon : Metric.cpu.icon
        let title = keys.map { key in
            let value = sample[key]
            switch key {
            case .power, .temperature:
                let number = value.map { String(format: "%.0f", $0) } ?? "—"
                return number + (key == .power ? "W" : "°")
            case .cpu, .gpu, .memory: return key.name + " " + key.label(value)
            case .fan: return value == nil ? "— RPM" : key.label(value)
            }
        }.joined(separator: "  ")
        return (showsIcon || keys.isEmpty ? icon : nil, title)
    }
}

@MainActor final class MonitorModel: ObservableObject {
    @Published var menuBar = MenuBarLayout.load() {
        didSet { menuBar.save() }
    }
    var onCustomizeMenuBar: (() -> Void)?
    @Published var appearance = RotorAppearance.saved {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: RotorAppearance.defaultsKey) }
    }
    @Published private(set) var rotation=ModelRotation(.fan)
    var selected:Metric { rotation.metric }
    let fanControl=FanControl()
    @Published var adjustingFan=false
    @Published private(set) var history: [Sample] = []
    @Published private(set) var metrics=Metric.allCases
    private var discovered=false
    func title(_ metric:Metric)->String { current?.title(metric) ?? metric.name }
    @Published var span: Double = 60
    @Published private(set) var inspected: Sample?
    @Published var visible = true
    private var frozen: [Sample]?
    var timeline: [Sample] { frozen ?? history }
    var duration: TimeInterval {
        guard let start=timeline.first, let end=timeline.last else { return 1 }
        return max(1,min(span,end.date.timeIntervalSince(start.date)))
    }
    func scrub(_ fraction: Double) {
        guard let end = timeline.last?.date else { return }
        let time = end.addingTimeInterval((min(1, max(0, fraction))-1)*duration)
        let available = timeline.filter { end.timeIntervalSince($0.date) <= span }
        guard let sample = available.min(by: {
            abs($0.date.timeIntervalSince(time)) < abs($1.date.timeIntervalSince(time))
        }) else { return }
        if frozen == nil { frozen = history }
        inspected = sample
    }
    func live() { frozen = nil; inspected = nil }
    func setVisible(_ show: Bool) {
        guard visible != show else { return }
        visible = show

        timer?.schedule(deadline: show ? .now() : .now()+3, repeating: show ? 1.0 : 3.0,
                        leeway: .milliseconds(show ? 90 : 300))
    }
    @Published var exploded = false
    @Published var slow = true
    @Published var pinned = false
    var current: Sample? { inspected ?? history.last }
    var onRead: ((Sample) -> Void)?
    private var timer: DispatchSourceTimer?
    func start() {
        guard timer == nil else { return }
        let queue = DispatchQueue(label: "Rotor.Sensors", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(90))
        timer.setEventHandler { [weak self, sampler = Sampler()] in
            let reading = sampler.next()
            DispatchQueue.main.async { self?.append(reading) }
        }
        self.timer = timer
        timer.resume()
    }
    func append(_ reading: Sample) {
        if let last = history.last, !(0...5).contains(reading.date.timeIntervalSince(last.date)) {
            live()
            history.removeAll(keepingCapacity: true)
        }
        if !discovered || reading.available.contains(where:{ !metrics.contains($0) }) {
            metrics = discovered ? Metric.allCases.filter { metrics.contains($0) || reading.available.contains($0) } : reading.available
            discovered=true
            if !metrics.contains(selected) { select(.cpu) }
        }
        if adjustingFan { fanControl.refreshComponent() }
        fanControl.observe(reading)
        history.append(reading)
        let cutoff = reading.date.addingTimeInterval(-301)
        if let i = history.firstIndex(where: { $0.date >= cutoff }), i > 0 { history.removeFirst(i) }
        onRead?(reading)
    }
    func stop() { timer?.cancel(); timer = nil }
    func toggleDetail() {
        exploded.toggle()
    }
    func select(_ metric: Metric) {
        guard metrics.contains(metric) else { return }
        if exploded { exploded=false }
        guard selected != metric else { return }
        if adjustingFan { adjustingFan=false }
        rotation=ModelRotation(metric,from:selected)
    }
}

struct ChartScale {
    let lower, upper: Double
    let mean, peak: Double?
    init(_ values: [Sample],_ metric: Metric) {
        let points=values.compactMap { $0[metric] }
        let hi=points.max() ?? 0,lo=points.min() ?? 0
        let minimum=[100.0,4,5,12,12,4][metric.id]
        let width=max(hi-lo,minimum)
        let end:Double = metric.id>=3 ? 100 : .infinity
        let center=(hi+lo)*0.5
        lower=max(0,floor(min(end-width,center-width*0.5)))
        upper=min(end,ceil(max(hi,lower+width)))
        var total=0.0, elapsed=0.0
        for (a,b) in zip(values,values.dropFirst()) {
            guard let x=a[metric], let y=b[metric] else { continue }
            let dt=b.date.timeIntervalSince(a.date)
            guard dt>0 && dt<=5 else { continue }
            total += dt*(x+y)*0.5
            elapsed += dt
        }
        mean=elapsed>0 ? total/elapsed : points.last
        peak=points.max()
    }
}

extension Date {
    var clockTime: String {
        formatted(.verbatim("\(hour:.twoDigits(clock:.twentyFourHour,hourCycle:.zeroBased)):\(minute:.twoDigits):\(second:.twoDigits)", locale:.current, timeZone:.current, calendar:.current))
    }
}

struct PowerMix {
    struct Part:Identifiable {
        let id:Int
        let watts:Double
        var name:String { ["CPU","GPU","内存","神经网络引擎","其余"][id] }
    }
    let total:Double?
    let parts:[Part]
    let balanced:Bool
    let percentages:[Int:Int]
    init(_ timeline:[Sample],at current:Sample) {
        // SMC is an instantaneous reading. Use the same trailing intervals for every rail.
        var time=0.0, energy=0.0
        var rails=Array<Double?>(repeating:0,count:4)
        let samples=timeline.filter { $0.date<=current.date }.suffix(7)
        for (a,b) in zip(samples,samples.dropFirst()).reversed() {
            let duration=b.date.timeIntervalSince(a.date)
            guard duration>0, duration<=5, let w=b[.power], time<5 else { break }
            let dt=min(5-time,duration)
            for k in rails.indices {
                if let j=rails[k], let p=b.componentWatts[k] { rails[k]=j+p*dt }
                else { rails[k]=nil }
            }
            time+=dt
            energy+=dt*w
        }
        let average=time>0 ? energy/time : current[.power]
        total=average
        var items=[Part]()
        if time>0, let cpu=rails[0], cpu>0 {
            for (i,j) in rails.enumerated() {
                if let j { items.append(Part(id:i,watts:j/time)) }
            }
        }
        let sum=items.reduce(0){ $0+$1.watts }
        balanced=sum>0 && sum<=(average ?? 0)
        if balanced, let average { items.append(Part(id:4,watts:average-sum)) }
        parts=items
        // Distribute rounding remainders so the displayed integers sum to 100%.
        var rounded=[Int:Int]()
        if balanced, let average {
            let shares=items.map { (id:$0.id, value:100*$0.watts/average) }
            for item in shares { rounded[item.id]=Int(item.value) }
            let remaining=100-rounded.values.reduce(0,+)
            let order=shares.sorted { a,b in a.value-floor(a.value) > b.value-floor(b.value) }
            for item in order.prefix(max(0,remaining)) { rounded[item.id,default:0]+=1 }
        }
        percentages=rounded
    }
}
