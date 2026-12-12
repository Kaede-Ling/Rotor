import Foundation
import Combine
import Darwin

struct FanState {
    let range:ClosedRange<Int>
    let modes:[Int32]
    let targets:[Double]
    let temperaturesReady:Bool
    let diagnostic:Int32?
    var systemManaged:Bool { (diagnostic ?? 0)==0 && modes.allSatisfy(rotorSystemMode) }
    var needsHandoff:Bool { diagnostic != nil && modes.contains(3) }
    init?(_ reading:Reading) {
        let fan=reading.control
        guard (1...4).contains(fan.count),fan.count==reading.fanCount,
              fan.minimum>0,fan.minimum<fan.maximum,fan.maximum<20000 else { return nil }
        range=Int(fan.minimum)...Int(fan.maximum)
        diagnostic=fan.mac168 ? fan.diagnostic:nil
        temperaturesReady=withUnsafePointer(to:reading) { rotorFanTemperaturesReady($0) }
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
    case automatic, authorizing, adjusting, manual, restoring, notice(String)
}

@MainActor final class FanControl:ObservableObject {
    @Published private(set) var phase:FanPhase = .automatic
    @Published private(set) var target:Int?
    @Published var selection:Int?
    func prepareSelection() {
        guard let sample=last,let info=sample.fanState else { return }
        selection=target ?? info.snapped(sample[.fan] ?? Double(info.range.lowerBound))
    }
    private var lease:FanLease?
    private var timer:Timer?
    private var reason:String?
    private var canceled=false
    var running:Bool { lease != nil }
    var busy:Bool { phase == .authorizing || phase == .restoring }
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
        if !status.temperaturesReady { return "芯片温度读数不全，暂时无法调速" }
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
        guard !busy,let sample=last,let info=sample.fanState,
              info.range.contains(rpm),unavailable(sample)==nil else { return }
        target=rpm
        if lease != nil {
            phase = .adjusting
            renew()
            return
        }
        reason=nil; canceled=false; requested=false
        let connection=FanLease()
        phase = .authorizing
        lease=connection
        do {
            try connection.start { [weak self] code in self?.finished(code) }
            let pulse=Timer(timeInterval:0.6,repeats:true) { [weak self] _ in
                Task { @MainActor in self?.renew() }
            }
            timer=pulse
            RunLoop.main.add(pulse,forMode:.common)
        } catch { finished(-1) }
    }

    private func renew() {
        guard let lease,let target,phase != .restoring else { return }
        if ProcessInfo.processInfo.thermalState.rawValue>=2 { restore(message:"系统热压力升高"); return }
        if phase == .authorizing {
            guard lease.accept() else { return }
            phase = .adjusting
        }
        guard let last, last.fanState?.temperaturesReady == true else {
            restore(message:"温度读数异常")
            return
        }
        if lease.send(target,probes:last.probes) { requested=true }
        else { restore(message:"调速连接中断") }
    }
    func restore(message:String?=nil) {
        guard let lease,phase != .restoring else { return }
        timer?.invalidate(); timer=nil
        canceled=phase == .authorizing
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
        switch canceled ? -2:result {
        case 0:
            if let reason { phase = .notice(reason+"，已恢复自动") }
            else { phase = .automatic }
        case -2: phase = .notice("已取消授权，未调速")
        case 1: phase = .notice("当前硬件不支持手动调速")
        case 2: phase = .notice("其他程序或系统正在控制风扇")
        case 3: phase = .notice("温度偏高，已退出手动调速")
        case 4: phase = .notice("传感器读数异常，已退出手动调速")
        case 5: phase = .notice("系统未接受目标转速，已退出手动调速")
        case 6: phase = .notice("实测转速未跟上目标，已恢复自动")
        case 7: phase = .notice("调速连接中断，已退出手动调速")
        case 8: phase = .notice("未能确认自动调速，请重启 Mac")
        case 9: phase = .notice("风扇控制权已变更，已停止调速")
        case 10: phase = .notice("系统未允许切换到手动调速")
        case 11: phase = .notice("调速保护程序不可用，已停止调速")
        default: phase = .notice("调速程序未正常完成，请核对风扇状态")
        }
        reason=nil
        onFinish?(result != 8)
    }
}

// A single user-authorized session, with no login item or persistent daemon.
// The process receives only RPM values over a local connection, never scripts.
@MainActor private final class FanLease {
    private var listener:Int32 = -1
    private var channel:Int32 = -1
    private let path=FileManager.default.temporaryDirectory.appendingPathComponent("rt-"+UUID().uuidString.prefix(16)).path
    private let process=Process()
    private let output=Pipe()

    static let authorization = """
    on run argv
        try
            return do shell script (item 1 of argv) with administrator privileges
        on error number -128
            return "-2"
        end try
    end run
    """
    private static func quote(_ s:String)->String {
        "'"+s.replacingOccurrences(of:"'",with:"'\\''")+"'"
    }
    static func command(helper:String,digest:String,path:String,pid:Int32) throws -> String {
        guard digest.count==64,digest.allSatisfy(\.isHexDigit),pid>1 else { throw CocoaError(.fileReadCorruptFile) }
        // Verify the exact copy being executed, in a directory private to the
        // authorization session. All paths are data, including the bundle path.
        return """
        set -eu
        umask 077
        d=$(/usr/bin/mktemp -d /private/tmp/Rotor.XXXXXXXX)
        trap '/bin/rm -f "$d/RotorFan"; /bin/rmdir "$d"' EXIT
        /bin/cp -X \(quote(helper)) "$d/RotorFan"
        sum=$(/usr/bin/shasum -a 256 "$d/RotorFan")
        test "${sum%% *}" = \(quote(digest))
        "$d/RotorFan" \(quote(path)) \(pid)
        """
    }
    func start(finished:@escaping @MainActor (Int)->Void) throws {
        guard let digest=Bundle.main.object(forInfoDictionaryKey:"RotorFanDigest") as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let tool=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RotorFan")
        let command=try Self.command(helper:tool.path,digest:digest,path:path,pid:getpid())
        listener=rotorListen(path)
        guard listener>=0 else { throw CocoaError(.fileWriteUnknown) }
        process.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
        process.arguments=["-e",Self.authorization,command]
        process.standardInput=FileHandle.nullDevice
        process.standardOutput=output
        process.standardError=FileHandle.nullDevice
        let pipe=output
        process.terminationHandler={ task in
            let data=pipe.fileHandleForReading.readDataToEndOfFile()
            let text=String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            let result=task.terminationStatus==0 ? (Int(text) ?? -1) : -1
            Task { @MainActor in finished(result) }
        }
        try process.run()
    }
    func accept()->Bool {
        guard listener>=0 else { return false }
        channel=rotorAccept(listener)
        if channel<0 { return false }
        closeListener()
        return true
    }
    func send(_ rpm:Int,probes:[Probe])->Bool {
        let keys=probes.map(\.key)
        return channel>=0 && rotorCommand(channel,Int32(rpm),keys,UInt32(keys.count))
    }
    func release() {
        if channel>=0 { _=rotorCommand(channel,0,nil,0) }
        else if process.isRunning { process.terminate() }
        closeChannel()
    }
    private func closeListener() {
        guard listener>=0 else { return }
        close(listener); listener = -1
        unlink(path)
    }
    func closeChannel() {
        closeListener()
        if channel>=0 { close(channel); channel = -1 }
    }
}
