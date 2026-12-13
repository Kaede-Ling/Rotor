import Foundation
import Combine
import Darwin

struct FanState {
    let range:ClosedRange<Int>
    let modes:[Int32]
    let targets:[Double]
    let temperatureStatus:Int
    var temperaturesReady:Bool { temperatureStatus==RotorSensorsReady }
    let diagnostic:Int32?
    var systemManaged:Bool { (diagnostic ?? 0)==0 && modes.allSatisfy(rotorSystemMode) }
    var needsHandoff:Bool { diagnostic != nil && modes.contains(3) }
    init?(_ reading:Reading) {
        let fan=reading.control
        guard (1...4).contains(fan.count),fan.count==reading.fanCount,
              fan.minimum>0,fan.minimum<fan.maximum,fan.maximum<20000 else { return nil }
        range=Int(fan.minimum)...Int(fan.maximum)
        diagnostic=fan.mac168 ? fan.diagnostic:nil
        temperatureStatus=withUnsafePointer(to:reading) { Int(rotorTemperatureStatus($0)) }
        modes=withUnsafeBytes(of:fan.mode) { Array($0.bindMemory(to:Int32.self).prefix(Int(fan.count))) }
        targets=withUnsafeBytes(of:fan.target) { Array($0.bindMemory(to:Double.self).prefix(Int(fan.count))) }
    }
    func snapped(_ raw:Double)->Int {
        let low=range.lowerBound,high=range.upperBound
        if raw<=Double(low) { return low }
        if raw>=Double(high) { return high }
        return min(high,max(low,Int((raw/50).rounded())*50))
    }
    func matches(_ rpm:Int,measured:[Double?])->Bool {
        (diagnostic ?? 0)>=0 && (diagnostic ?? 0)<=1 &&
        modes.allSatisfy { $0==1 } && targets.allSatisfy { abs($0-Double(rpm))<=1 }
        && measured.count==modes.count && measured.allSatisfy {
            guard let actual=$0 else { return false }
            return abs(actual-Double(rpm))<=max(140,0.08*Double(rpm))
        }
    }
}

enum FanPhase:Equatable {
    case automatic, connecting, adjusting, manual, restoring, unconfirmed, notice(String)
}

@MainActor final class FanControl:ObservableObject {
    @Published private(set) var phase:FanPhase = .automatic
    @Published private(set) var target:Int?
    @Published var selection:Int?
    @Published private(set) var preparing=false
    @Published private(set) var setupError:String?
    @Published private(set) var component:FanComponent = .missing
    private let detect:()->FanComponent
    // The running service may reject a client even when its files look current.
    private var pairingRejected=false

    func refreshComponent() {
        let detected=detect()
        let state:FanComponent=pairingRejected && detected == .ready ? .outdated:detected
        if component != state {
            setupError=nil
            component=state
        }
    }
    func prepareSelection() {
        refreshComponent()
        guard let sample=last,let info=sample.fanState else { return }
        selection=target ?? info.snapped(sample[.fan] ?? Double(info.range.lowerBound))
    }
    private let connect:()->Int32
    init(connect:@escaping ()->Int32=rotorConnect,detect:@escaping ()->FanComponent={ .current }) {
        self.connect=connect
        self.detect=detect
    }
    // Installer authorization never implies permission to change RPM.
    func enable(open:@escaping @MainActor () async throws -> Void=FanInstaller.open) {
        refreshComponent()
        guard component.action != nil,!running,!busy else { return }
        phase = .automatic
        setupError=nil
        preparing=true
        Task {
            do {
                try await open()
                pairingRejected=false
            }
            catch is CancellationError { /* Leave the same action available. */ }
            catch FanInstaller.Failure.invalidApp { setupError="无法验证调速组件，请重新下载 Rotor" }
            catch { setupError="调速组件安装失败，请重试" }
            preparing=false
            refreshComponent()
        }
    }
    private var lease:FanLease?
    private var timer:Timer?
    private var reason:String?
    var running:Bool { lease != nil }
    var busy:Bool { preparing || phase == .connecting || phase == .restoring || phase == .unconfirmed }
    var onFinish:((Bool)->Void)?
    private var requested=false
    private(set) var last:Sample?

    func observe(_ sample:Sample) {
        last=sample
        if running && phase != .restoring {
            if (sample[.temperature] ?? 0)>=95 { restore(message:"芯片温度偏高"); return }
            if sample.fanState?.temperaturesReady != true { restore(message:"温度读数异常"); return }
        }
        guard phase == .manual || phase == .adjusting,let rpm=target else { return }
        let matches=sample.fanState?.matches(rpm,measured:sample.fans)==true
        let next:FanPhase=matches ? .manual:.adjusting
        if phase != next { phase=next }
    }
    func unavailable(_ s:Sample)->String? {
        guard let status=s.fanState else { return "这台 Mac 未提供可用的调速接口" }
        if (s[.temperature] ?? 0)>=95 || ProcessInfo.processInfo.thermalState.rawValue>=2 {
            return "芯片温度偏高，请使用系统自动调速"
        }
        switch status.temperatureStatus {
        case RotorMissingPerformance: return "暂时读不到性能核温度，保持自动调速"
        case RotorMissingEfficiency: return "暂时读不到能效核温度，保持自动调速"
        case RotorMissingGPU: return "暂时读不到 GPU 温度，保持自动调速"
        case RotorSensorsReady: break
        default:
            if let failed=s.probes.first(where:{ !$0.value.isFinite }) {
                return "读不到 \(failed.name) 的温度，暂时无法调速"
            }
            return "芯片温度读数不全，暂时无法调速"
        }
        if status.modes.contains(-1) || !status.targets.allSatisfy(\.isFinite) ||
            s.fans.contains(where:{$0==nil}) { return "风扇读数不全，暂时无法调速" }
        if status.diagnostic == -1 { return "无法确认散热控制状态，暂时无法调速" }
        if !running && status.diagnostic == 1 { return "散热控制已被占用，暂时无法调速" }
        if !running && status.diagnostic == nil && status.modes.contains(3) {
            return "当前系统模式不支持手动调速"
        }
        if !running && status.needsHandoff && !status.modes.allSatisfy({ $0==3 }) {
            return "两枚风扇的控制状态不一致，请稍后重试"
        }
        if !running && !status.systemManaged { return "风扇控制模式不支持切换" }
        return nil
    }

    func apply(_ rpm:Int) {
        if !running {
            refreshComponent()
            guard component == .ready else { return }
        }
        guard !busy,let sample=last,let info=sample.fanState,
              info.range.contains(rpm),unavailable(sample)==nil else { return }
        target=rpm
        if lease != nil {
            phase = .adjusting
            renew()
            return
        }
        reason=nil
        requested=false
        let channel=connect()
        guard channel>=0 else {
            target=nil
            phase = .notice("调速组件未连接，请检查后台项目")
            return
        }
        phase = .connecting
        let connection=FanLease(channel)
        lease=connection
        let pulse=Timer(timeInterval:0.6,repeats:true) { [weak self, weak connection] _ in
            Task { @MainActor in
                if let connection,self?.lease === connection { self?.renew() }
            }
        }
        timer=pulse
        RunLoop.main.add(pulse,forMode:.common)
    }

    private func renew() {
        guard let lease,let target else { return }
        if let code=lease.readStatus() {
            guard code==RotorReady && phase == .connecting else {
                finished(code==RotorReady ? -1:code)
                return
            }
            phase = .adjusting
        }
        if phase == .restoring || phase == .connecting { return }
        if ProcessInfo.processInfo.thermalState.rawValue>=2 { restore(message:"系统热压力升高"); return }
        guard let last, last.fanState?.temperaturesReady == true else {
            restore(message:"温度读数异常")
            return
        }
        if lease.send(target,probes:last.probes) { requested=true }
        else { restore(message:"调速连接中断") }
    }
    // Cancelling a pending connection finishes synchronously. AppKit only
    // needs a deferred reply while a real hand-back is still outstanding.
    func prepareToQuit()->Bool {
        restore()
        return !running
    }
    func restore(message:String?=nil) {
        guard let lease,phase != .restoring else { return }
        if phase == .connecting {
            finished(-2)
            return
        }
        phase = .restoring
        reason=message
        lease.release()
    }
    private func finished(_ result:Int) {
        timer?.invalidate(); timer=nil
        lease?.closeChannel()
        if result==8 || (result<0 && requested) {
            // If the session exited without a verified release, check with a
            // fresh connection before allowing the application to terminate.
            phase = .restoring
            let count=last?.fanCount
            let checkHandoff=last?.fanState?.diagnostic != nil
            Task {
                let released=await Task.detached {
                    // The independent guard may still be waiting for a pending
                    // write (1 s) or returning the global flag (another 1 s).
                    for attempt in 0...6 {
                        try? await Task.sleep(nanoseconds:attempt==0 ? 1_200_000_000:250_000_000)
                        if let state=Sampler().next().fanState,state.modes.count==count,
                           state.systemManaged && (!checkHandoff || state.diagnostic==0) { return true }
                    }
                    return false
                }.value
                complete(released ? 7:8)
            }
        } else { complete(result) }
    }
    private func complete(_ result:Int) {
        lease=nil
        target=nil
        switch result {
        case 0:
            if let reason { phase = .notice(reason+"，已恢复自动") }
            else { phase = .automatic }
        case -2: phase = .notice("已取消调速")
        case 1: phase = .notice("当前硬件不支持手动调速")
        case 2: phase = .notice("其他程序或系统正在控制风扇")
        case 3: phase = .notice("温度偏高，已退出手动调速")
        case 4: phase = .notice("传感器读数异常，已退出手动调速")
        case 5: phase = .notice("系统未接受目标转速，已退出手动调速")
        case 6: phase = .notice("实测转速未跟上目标，已恢复自动")
        case 7: phase = .notice("调速连接中断，已退出手动调速")
        case 8: phase = .unconfirmed
        case 9: phase = .notice("风扇控制权已变更，已停止调速")
        case 10: phase = .notice("系统未允许切换到手动调速")
        case 11: phase = .notice("调速保护程序不可用，已停止调速")
        case Int(RotorWrongBuild):
            pairingRejected=true
            refreshComponent()
            phase = .automatic
        default: phase = .notice("调速组件未响应，请检查后台项目")
        }
        reason=nil
        onFinish?(result != 8)
    }
}

// The app never sends a target until the installed helper acknowledges
// this build. Keep reading after release to confirm the hand-back result.
@MainActor private final class FanLease {
    private var channel:Int32
    private var deadline:TimeInterval?
    init(_ fd:Int32) {
        channel=fd
        deadline=ProcessInfo.processInfo.systemUptime+8
    }
    deinit { if channel>=0 { close(channel) } }

    func readStatus()->Int? {
        var byte:UInt8=0
        let n=recv(channel,&byte,1,MSG_DONTWAIT)
        if n==1 {
            deadline=nil
            return Int(byte)
        }
        if n==0 || (errno != EAGAIN && errno != EINTR) { return -1 }
        if let deadline,ProcessInfo.processInfo.systemUptime>deadline { return -1 }
        return nil
    }
    func send(_ rpm:Int,probes:[Probe])->Bool {
        let keys=probes.map(\.key)
        return rotorCommand(channel,Int32(rpm),keys,UInt32(keys.count))
    }
    func release() {
        _=rotorCommand(channel,0,nil,0)
        shutdown(channel,SHUT_WR)
        deadline=ProcessInfo.processInfo.systemUptime+8
    }
    func closeChannel() {
        if channel>=0 { close(channel); channel = -1 }
    }
}
