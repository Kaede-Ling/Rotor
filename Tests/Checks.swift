import Foundation
@main struct Checks {
    static func expect(_ pass:Bool,_ what:String) {
        if !pass { fatalError("检查失败，"+what) }
        print("通过  "+what)
    }
    @MainActor static func main() {
        var a=Reading()
        a.fanCount=1; a.fans.0=1050; a.rpm=1050
        a.count=2
        a.vmValid=true
        a.total.0=UInt32.max-10
        a.busy.0=UInt32.max-7
        a.total.1=100
        a.busy.1=50
        a.swapIn=99
        a.swapOut=4
        var b=a
        b.total.0 &+= 100; b.total.1+=100
        b.busy.0 &+= 30; b.busy.1+=10
        b.swapIn+=128; b.swapOut+=64
        b.temperatures.0=82.5; b.temperatures.1=56.75
        b.keys.0=0x54703030; b.keys.1=0x54673038; b.probes=2
        b.hottest=82.5; b.renderer=41; b.tiler=20; b.gpu=42
        b.swap=1.8; b.swapTotal=3.0; b.compressed=5.1; b.used=26
        let clock=Date()
        func point(_ t:Double, _ w:Double, prior:Reading?=a) -> Sample {
            var input=b; input.watts=w
            return Sample(input,last:prior,interval:2,date:clock.addingTimeInterval(t),topology:Topology())
        }
        let s=point(0,10)
        var bar = MenuBarLayout()
        let standard = bar.content(for:s, available:s.available)
        expect(standard.icon == Metric.fan.icon && standard.title == "10W  82°","菜单栏默认显示图标、整机功耗和芯片最高温")
        bar.set(.cpu, visible:true, in:s.available)
        bar.set(.cpu, visible:true, in:s.available)
        bar.move(.cpu, by:-1, in:s.available)
        bar.set(.power, visible:false, in:s.available)
        bar.showsIcon = false
        let textOnly = bar.content(for:s, available:s.available)
        expect(textOnly.icon == nil && textOnly.title == "CPU 20%  82°","菜单栏可以隐藏图标、移除读数和调整顺序，同一读数只显示一次")
        let suite = "RotorChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        bar.save(to:defaults)
        expect(MenuBarLayout.load(from:defaults) == bar,"重启后保留菜单栏的图标选择和读数顺序")
        var delayed = MenuBarLayout(showsIcon:false,readings:[.cpu,.power,.memory])
        let early: [Metric] = [.cpu,.memory,.temperature]
        delayed.move(.memory, by:-1, in:early)
        expect(delayed.selected(in:early) == [.memory,.cpu] && delayed.readings == [.memory,.power,.cpu],
               "移动读数时保留尚未读到的功耗及其位置")
        delayed.set(.cpu, visible:false, in:early)
        delayed.set(.temperature, visible:true, in:early)
        delayed.save(to:defaults)
        expect(MenuBarLayout.load(from:defaults).selected(in:s.available) == [.memory,.power,.temperature],
               "启动时增删其他读数并保存后，功耗恢复可读时仍按原位置显示")
        var initial = MenuBarLayout()
        initial.set(.memory, visible:true, in:early)
        expect(initial.selected(in:s.available) == [.power,.temperature,.memory],
               "首次勾选时还未上报功耗，发现功耗后仍显示默认读数")
        initial = MenuBarLayout()
        let basic: [Metric] = [.cpu,.memory]
        initial.set(.memory, visible:true, in:basic)
        initial.move(.memory, by:-1, in:basic)
        initial.save(to:defaults)
        let restored = MenuBarLayout.load(from:defaults)
        expect(restored.selected(in:basic) == [.memory,.cpu] && restored.selected(in:s.available) == [.power,.temperature,.memory],
               "恢复默认后在两项传感器就绪前排序，临时 CPU 读数不替代已保存的功耗和温度")
        initial.set(.cpu, visible:true, in:s.available)
        expect(initial.selected(in:s.available) == [.power,.temperature,.memory,.cpu],
               "主动勾选 CPU 后不再随功耗和温度隐藏")
        defaults.removePersistentDomain(forName:suite)
        bar.set(.temperature, visible:false, in:s.available)
        bar.set(.cpu, visible:false, in:s.available)
        let iconOnly = bar.content(for:s, available:s.available)
        expect(iconOnly.icon == Metric.fan.icon && iconOnly.title.isEmpty,"移除最后一项读数后仍能点菜单栏图标")
        let percent = MenuBarLayout(readings:[.cpu,.gpu,.memory]).content(for:s, available:s.available)
        expect(percent.title == "CPU 20%  GPU 42%  内存 " + Metric.memory.label(s[.memory]),"三项百分比均有名称")
        expect(Set(Metric.allCases.map(\.scene)).count==6,"六个指标分别进入独立场景")
        expect(s[.cpu]==20 && s.cores==[0.3,0.1],"逐核时间差和计数器回绕")
        expect(s.busiest==0 && s.hottest?.name=="Tp00" && s.gpuProbes.first?.name=="Tg08","热点和温度分组")
        expect(s.renderer==41 && s.tiler==20 && s[.gpu]==42,"整机 GPU 和流水线分别取值")
        expect(Topology.validMasks([987,987],groups:2,slots:20,active:16) &&
           !Topology.validMasks([987,987],groups:2,slots:20,active:20),"启用位和系统总数不一致时拒绝错误分簇")
        expect(s.incoming==1 && s.outgoing==0.5 && s.swap==1.8 && s.swapTotal==3,"区分交换容量、换入、换出")
        expect(point(1,11,prior:b).incoming==0 && point(1,11,prior:nil)[.cpu]==nil,"空闲交换和缺失样本")
        expect(s.cpuPeak?.name=="Tp00" && s.gpuPeak?.name=="Tg08","芯片两侧使用各组有效最高温")
        expect(ThermalPalette.color(65)==ThermalPalette.stops[2] &&
               ThermalPalette.color(105)==ThermalPalette.stops.last!,"探头色标和温度使用同一刻度")
        for rate in [60,75,120,150] {
            var live=RotorMotion()
            let step=1/Float(rate)
            live.advance(rpm:1000,dt:step,slow:false)
            let expected=2*Float.pi*1000/60*step
            expect(abs(live.phase-expected)<0.0001 && live.blur<0.8 && live.air>0,
                   "原速在 \(rate) 帧保留真实转角、叶片和位移参照")
        }
        var slow=RotorMotion()
        slow.advance(rpm:1000,dt:1.0/30,slow:true)
        expect(abs(slow.phase-(Float.pi/108))<0.0001 && slow.blur==0,"慢放保持 1/120")
        let held=slow.phase
        slow.advance(rpm:0,dt:1,slow:false)
        expect(slow.phase==held && slow.blur==0,"停转时标记也停止")
        var device=b
        device.fanCount=0
        device.rpm = .nan
        func fixture(_ r:Reading) -> Sample {
            Sample(r,last:a,interval:1,date:clock.addingTimeInterval(1),topology:Topology())
        }
        let air=MonitorModel()
        air.append(fixture(device))
        air.select(.fan)
        expect(air.metrics.count==5 && !air.metrics.contains(.fan) && air.selected == .cpu,"无风扇从 CPU 启动并隐藏风扇入口")
        device.fanCount=1; device.rpm=0; device.fans.0=0
        let fanOnly = MenuBarLayout(showsIcon:false,readings:[.fan])
        expect(fanOnly.content(for:fixture(device),available:s.available).title == "0 RPM","菜单栏保留停转读数")
        let absent = fanOnly.content(for:air.current!,available:air.metrics)
        expect(absent.title.isEmpty && absent.icon == Metric.cpu.icon,"无风扇机型使用仅含风扇的设置也保留可点击入口")
        expect(fixture(device).available.contains(.fan) && fixture(device)[.fan]==0,"零转速保留风扇")
        device.fanCount=2; device.rpm=2200; device.fans.0 = .nan; device.fans.1=2200
        expect(fixture(device).fans == [nil,2200] && fixture(device).title(.fan)=="最快风扇","双扇缺读不显示成停转")
        device.watts = .nan; device.gpu = .nan; device.probes=0; device.hottest = .nan
        let sparse = fixture(device)
        expect(MenuBarLayout().content(for:sparse,available:sparse.available).title == "CPU 20%","无功耗及温度的机型默认显示 CPU 占用")
        let missingReadings = MenuBarLayout(readings:[.power,.gpu,.temperature]).content(for:sparse,available:s.available)
        expect(missingReadings.title == "—W  GPU —  —°","菜单栏临时缺读时保留位置，不误报零值")
        expect(fixture(device).available == [.fan,.cpu,.memory],"缺少功耗和探头时保留可读入口")
        device.probes=107; device.keys.106=0x5467304c; device.temperatures.106=98.5
        expect(fixture(device).gpuPeak?.value == 98.5 && fixture(device).probes.count==107,"超过 80 个探头仍参与峰值统计")
        expect(Probe(key:0x54653035,value:40).cpu && Probe(key:0x54663034,value:40).cpu &&
               !Probe(key:0x54663234,value:40).cpu,"识别 Te 与两类 Tf 探头")
        typealias C=Topology.Core
        let chip=[C(id:0,die:0,group:0,kind:69),C(id:1,die:0,group:1,kind:80),
                  C(id:2,die:1,group:0,kind:69),C(id:3,die:1,group:1,kind:80)]
        let banks=Topology.clusters(chip,count:4,hasSuper:false)
        expect(banks.count==4 && banks[0].name=="能效核" && banks[1].name=="性能核","跨晶粒重复簇编号保持分离")
        expect(Topology.clusters([chip[0],C(id:1,die:0,group:0,kind:80)],count:2,hasSuper:false).isEmpty &&
               Topology.clusters(chip,count:5,hasSuper:false).isEmpty,"类型冲突或缺核时隐藏簇推断")
        let pm=fixture(b)
        var load=b
        load.watts=20; load.joules=(6,4,2,0)
        func power(_ v:Reading)->PowerMix {
            let end=Sample(v,last:b,interval:1,date:clock.addingTimeInterval(2),topology:Topology())
            return PowerMix([pm,end],at:end)
        }
        let mix=power(load)
        expect(mix.balanced && mix.parts.map(\.watts)==[6,4,2,0,8],"功耗差额与分项和等于整机")
        load.watts=18
        expect(power(load).percentages.values.reduce(0,+)==100,"功耗占比取整后合计 100%")
        load.watts=8
        expect(!power(load).balanced && power(load).parts.count==4,"分项超过整机时不显示虚假占比")
        load.joules=(0,0,0,0)
        expect(power(load).parts.isEmpty && !power(load).balanced,"能耗计数停滞回到总表统计")
        var controllable=b
        controllable.control.count=1
        controllable.control.minimum=1000
        controllable.control.maximum=4900
        controllable.control.target.0=1800
        expect(FanState(b)==nil && FanState(controllable)?.range==1000...4900,"只有完整的控制接口才开放调速")
        expect(FanState(controllable)?.matches(1800,measured:[1800])==false,"自动模式不误报手动调速")
        expect(FanState(controllable)?.snapped(1797)==1800 && FanState(controllable)?.snapped(4910)==4900,
               "预选转速按 50 RPM 取整且不超过硬件范围")
        let selection=FanControl()
        selection.observe(fixture(controllable)); selection.prepareSelection()
        selection.selection=1800
        selection.observe(fixture(controllable))
        expect(selection.selection==1800 && selection.target==nil && !selection.running,
               "更新实测读数时保留预选值，未应用不启动控制")
        controllable.control.mode.0=1
        expect(FanState(controllable)?.matches(1800,measured:[1100])==false &&
               FanState(controllable)?.matches(1800,measured:[1797])==true,"核对目标寄存器和转速计")
        controllable.control.count=2; controllable.fanCount=2
        controllable.control.mode.1=1; controllable.control.target.1=1800
        expect(FanState(controllable)?.matches(1800,measured:[1800,nil])==false &&
               FanState(controllable)?.matches(1800,measured:[1800,1810])==true,"双扇均达到目标才显示手动")
        var readyDevice=controllable
        readyDevice.control.mode=(0,0,0,0)
        readyDevice.fans=(0,0,0,0)
        let sessionSample=fixture(readyDevice)
        // A real local socket, no connection to launchd or to any hardware.
        var peers=[Int32](repeating:-1,count:2)
        let sessions=FanControl(connect:{
            precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&peers)==0)
            return peers[0]
        },detect:{ .ready })
        func reply(_ status:Int) {
            var byte=UInt8(status)
            precondition(send(peers[1],&byte,1,0)==1)
        }
        func received()->Int32? {
            var cmd=FanCommand()
            let size=MemoryLayout<FanCommand>.size
            return recv(peers[1],&cmd,size,MSG_DONTWAIT)==size ? cmd.rpm:nil
        }
        func waitUntil(_ ready:()->Bool) {
            let end=Date().addingTimeInterval(3)
            while !ready() && Date()<end { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
        }
        // Local files stand in for the Installer payload. No system service
        // or Installer is started, even when this runs on an equipped Mac.
        do {
            let fm=FileManager.default,lib=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at:lib) }
            let tool=lib.appendingPathComponent("PrivilegedHelperTools/"+FanInstaller.label)
            let job=lib.appendingPathComponent("LaunchDaemons/"+FanInstaller.label+".plist")
            let pin=tool.appendingPathExtension("cdhash"),hash=Data(repeating:0x57,count:20)
            var listening=false,opens=0,connections=0
            let setup=FanControl(connect:{ connections+=1;return -1 },detect:{
                FanComponent.detect(in:lib,hash:hash,available:listening)
            })
            setup.observe(sessionSample)
            setup.prepareSelection()
            setup.selection=2100
            expect(setup.component.action=="启用调速" && opens==0,"未安装时提供启用入口，查看和预选不启动安装器")
            setup.enable { opens+=1 }
            setup.enable { opens+=1 }
            setup.apply(2100)
            waitUntil { !setup.preparing }
            expect(opens==1 && connections==0 && setup.component == .missing && !setup.running,
                   "准备中不会重复打开安装器，取消后不发调速命令")
            setup.enable { throw CancellationError() }
            waitUntil { !setup.preparing }
            expect(setup.setupError==nil && setup.selection==2100 && !setup.running && connections==0,
                   "取消授权后可继续拖动单一转速滑块，不自动应用")
            setup.enable { throw FanInstaller.Failure.package }
            waitUntil { !setup.preparing }
            expect(setup.setupError != nil && !setup.running && setup.target==nil,
                   "安装失败时保留自动调速和重试入口")
            let install=try FanInstaller.installationScript(digest:Data(repeating:0xaa,count:32),client:hash,length:20000)
            var scriptError:NSDictionary?
            expect(NSAppleScript(source:install)?.compileAndReturnError(&scriptError)==true,
                   "安装授权脚本可编译，测试期间不执行")
            expect((try? FanInstaller.installationScript(digest:Data(),client:hash,length:1))==nil &&
                   (try? FanInstaller.installationScript(digest:Data(repeating:0xaa,count:32),client:Data(),length:1))==nil,
                   "缺少安装包摘要或运行进程签名时不生成授权请求")
            setup.enable { throw FanInstaller.Failure.invalidApp }
            waitUntil { !setup.preparing }
            expect(setup.setupError != nil && setup.target==nil,"无法验证组件时保留系统自动调速，允许重试")
            for path in [job,tool] {
                try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
                try Data().write(to:path)
            }
            try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:tool.path)
            listening=true
            setup.refreshComponent()
            expect(setup.component.action=="更新组件" && setup.setupError==nil,"识别已安装的 1.8 组件")
            try Data(repeating:0x12,count:20).write(to:pin)
            setup.refreshComponent()
            expect(setup.component == .outdated,"相同版本号、不同构建的组件仍需更新")
            setup.enable { opens+=1;try hash.write(to:pin) }
            waitUntil { !setup.preparing }
            expect(opens==2 && setup.component == .ready && setup.component.action==nil &&
                   setup.selection==2100 && setup.target==nil && !setup.running && connections==0,
                   "安装后保留预选，未点应用不连接、不写入")
            listening=false
            setup.refreshComponent()
            setup.enable { opens+=1 }
            expect(setup.component == .inactive && setup.component.action==nil && !setup.preparing &&
                   opens==2 && connections==0,"后台项目关闭时显示检查提示，不要求重新安装")
            listening=true
            setup.refreshComponent()
            expect(setup.component == .ready && setup.component.hint==nil,"组件重新就绪后恢复应用入口")
        } catch { fatalError("调速组件模拟失败，\(error)") }
        sessions.observe(sessionSample)
        for _ in 0..<2 {
            sessions.apply(1800)
            expect(sessions.phase == .connecting && received()==nil,"调速组件确认前不发送转速")
            reply(RotorReady)
            waitUntil { sessions.phase != .connecting }
            expect(received()==1800 && sessions.phase == .adjusting,"新会话复用已安装组件")
            sessions.apply(1900)
            expect(received()==1900,"同一会话调整转速")
            expect(!sessions.prepareToQuit(),"已发出调速命令时要等交还确认再退出")
            expect(received()==0 && sessions.phase == .restoring,"等待组件核对自动调速")
            reply(0)
            waitUntil { !sessions.running }
            expect(sessions.phase == .automatic && !sessions.running,"收到交还结果才结束")
            close(peers[1])
        }
        sessions.apply(1800)
        reply(RotorWrongBuild)
        waitUntil { !sessions.running }
        sessions.refreshComponent()
        expect(!sessions.running && received()==nil && sessions.component.action=="更新组件",
               "组件拒绝配对时不发送指令，即使磁盘摘要匹配也显示更新组件")
        close(peers[1])
        sessions.enable { throw CancellationError() }
        waitUntil { !sessions.preparing }
        sessions.apply(1800)
        expect(!sessions.running && sessions.component.action=="更新组件","取消更新后仍可更新，不重试已拒绝的调速请求")
        sessions.enable { throw FanInstaller.Failure.package }
        waitUntil { !sessions.preparing }
        expect(sessions.component.action=="更新组件" && sessions.setupError != nil,"失败后保留更新入口")
        sessions.enable { }
        waitUntil { !sessions.preparing }
        expect(sessions.component == .ready && sessions.component.action==nil && !sessions.running,
               "更新成功后才恢复应用入口，仍需用户明确应用")
        sessions.apply(1800)
        expect(sessions.prepareToQuit() && !sessions.running && received()==nil,"连接中退出可同步完成，不先回复再等待")
        close(peers[1])
        sessions.apply(1800)
        close(peers[1])
        waitUntil { !sessions.running }
        expect(!sessions.running && sessions.target==nil,"握手断开后可重新操作")
        var m4=controllable
        m4.m4Pro=true
        m4.fans=(0,0,0,0); m4.rpm=0
        m4.control.mode=(3,3,0,0); m4.control.target=(0,0,0,0)
        var seen=false
        rotorRecordTemperature(&m4,0x54653035,58.4,&seen)
        var unused=false
        rotorRecordTemperature(&m4,0x54703044,-4,&unused)
        rotorRecordTemperature(&m4,0x54703056,0,&unused)
        let idle=fixture(m4)
        expect(idle.fanState?.systemManaged==true && idle.fans==[0,0] && idle.probes.count==3 &&
               idle.fanState?.temperaturesReady==true && idle.fanState?.matches(1800,measured:[0,0])==false,
               "M4 Pro 模式 3 和停转风扇可以识别，忽略从未有效的占位温度")
        expect(selection.unavailable(idle) != nil,"其他机型的模式 3 仅用于确认系统接管，不能直接申请手动")
        m4.control.mac168=true
        expect(FanState(m4)?.needsHandoff==true && FanState(m4)?.systemManaged==true,
               "Mac16,8 模式 3 需要临时切换散热控制")
        var missing=m4
        missing.keys.0=0x54707830
        expect(selection.unavailable(fixture(missing))?.contains("性能核")==true,"仅剩汇总值时指出缺少性能核温度")
        missing=m4
        missing.keys.1=0x54703042
        expect(selection.unavailable(fixture(missing))?.contains("GPU")==true,"明确提示缺少 GPU 温度")
        missing=m4
        missing.keys.2=0x54703042
        expect(selection.unavailable(fixture(missing))?.contains("能效核")==true,"明确提示缺少能效核温度")
        expect(selection.unavailable(fixture(m4))==nil,"缺读恢复后自动解除温度限制")
        m4.control.diagnostic=1
        expect(FanState(m4)?.systemManaged==false && selection.unavailable(fixture(m4)) != nil,
               "Mac16,8 仍在诊断状态时不误报自动，不开启第二个会话")
        m4.control.diagnostic = -1
        expect(FanState(m4)?.systemManaged==false && selection.unavailable(fixture(m4)) != nil,
               "读取不到诊断状态时既不申请控制也不确认恢复")
        m4.control.diagnostic=0
        m4.control.mac168=false
        m4.control.mode.0=1
        expect(FanState(m4)?.systemManaged==false,"另一程序控制任一风扇时不接管")
        m4.control.mode.0=2
        expect(FanState(m4)?.systemManaged==false,"未知模式不允许调速")
        m4.control.mode.0=3
        rotorRecordTemperature(&m4,0x54703044,0,&seen)
        expect(FanState(m4)?.temperaturesReady==false && selection.unavailable(fixture(m4)) != nil,
               "先前有效的温度探头失效时面板禁止调速")
        let face=ModelPose()
        let angled=face.dragged(dx:88,dy:31)
        let limit=ModelPose.maxTilt
        var sameRates=true, frontOnly=true, immediateReturn=true, centered=true
        for key in Metric.allCases {
            var state=ModelAngles(key)
            let initial=state.overview
            state.drag(key,dx:40,dy:23,expanded:false)
            let moved=state.overview
            if abs(moved.yaw-initial.yaw-0.36)>0.0001 || abs(moved.pitch-initial.pitch-0.161)>0.0001 { sameRates=false }
            state.drag(key,dx:-40,dy:-23,expanded:false)
            if abs(state.overview.yaw-initial.yaw)+abs(state.overview.pitch-initial.pitch)>0.0001 { centered=false }
            for dx:Float in [-800,-125,0,125,800] {
                for dy:Float in [-800,-175,0,175,800] {
                    state=ModelAngles(key)
                    state.drag(key,dx:dx,dy:dy,expanded:false)
                    for split:Float in [0,0.25,0.5,0.75,1] {
                        let pose=state.visible(key,split:split)
                        let board=key == .cpu || key == .gpu || key == .memory
                        let normal=cos(pose.pitch)*(board ? 1:cos(pose.yaw))
                        if normal<cos(limit)-0.0001 { frontOnly=false }
                    }
                }
            }
            state=ModelAngles(key)
            state.drag(key,dx:0,dy:2000,expanded:false)
            let peak=state.overview.pitch
            state.drag(key,dx:0,dy:-1,expanded:false)
            if abs(peak-state.overview.pitch-0.007)>0.0001 { immediateReturn=false }
        }
        expect(sameRates,"六种模型用 CPU、GPU 的横向和纵向拖动灵敏度")
        expect(centered,"六种模型正反拖动回到各自的起始角度")
        expect(frontOnly,"六种模型横拖、斜拖及展开时均在正面可视范围内")
        expect(immediateReturn,"到达俯仰上限后反拖一点立即回转")
        let above=face.dragged(dx:120,dy:200), below=face.dragged(dx:120,dy:-200)
        expect(above.yaw==below.yaw && above.pitch == -below.pitch,"大幅斜拖向上和向下到达相同倾角")
        for key in [Metric.temperature,.power,.fan] {
            var state=ModelAngles(key)
            state.drag(key,dx:1000,dy:0,expanded:false)
            let right=state.overview
            state.drag(key,dx:-1,dy:0,expanded:false)
            expect(right.yaw>0.99 && right.yaw<=limit && abs(right.yaw-state.overview.yaw-0.009)<0.0001,
                   key.name+"横拖不翻面，反向立即生效")
        }
        var fanAngles=ModelAngles(.fan)
        let folded=fanAngles.overview
        let layers=fanAngles.fanLayers
        fanAngles.drag(.fan,dx:-44,dy:-30,expanded:true)
        let leftFan=fanAngles.visible(.fan,split:1)
        expect(abs(leftFan.yaw+0.396)<0.0001 && abs(leftFan.pitch-layers.pitch+0.21)<0.0001,"拆开的风扇能左右转，纵向拖动不再缩至一成")
        fanAngles.drag(.fan,dx:1000,dy:-1500,expanded:true)
        let open=fanAngles.visible(.fan,split:1)
        expect(open.yaw>0 && open.pitch>=ModelPose.openFloor && cos(open.yaw)*cos(open.pitch)>=cos(limit)-0.0001,"风扇展开极限保留三层间距")
        expect(fanAngles.visible(.fan,split:0)==folded,"合拢后恢复风扇原始角度")
        expect(angled.displayed(split:1)==face && angled.displayed(split:0)==angled,"进入详情转正，退出恢复原角度")
        var fits=true, separated=true, legible=true, clearCaption=true, centeredFace=true
        // Project the actual rounded corners, including the end caps at both depths.
        func checkBounds(_ pose:ModelPose, _ aspect:Float, chip:Bool, split:Float=0) -> Bool {
            let canvas=max(1,aspect), span=min(canvas,1.48)
            let sx=chip ? span*0.82:span+(canvas*1.044-span)*split
            let sy:Float=chip ? 0.94:1+0.60*split
            let w=sx*(chip ? 1.09:1.025), h=sy*(chip ? 0.883:0.624)
            let depth:Float=chip ? 0.12:0.19, radius:Float=chip ? 0.126:0.187
            let a=cos(pose.yaw), b=abs(sin(pose.yaw)*sin(pose.pitch))
            let edge=a*(w-sx*radius)+b*(h-sy*radius)+hypot(a*sx,b*sy)*radius
            let zoom=ModelPose.meterScale(aspect:aspect,chip:chip,split:split)
            let x=zoom*(edge+abs(sin(pose.yaw))*cos(pose.pitch)*depth)
            let y=zoom*(cos(pose.pitch)*h+abs(sin(pose.pitch))*depth)
            if pose.captionOpacity>0 && split<1.0/3.0 {
                let baseline:Float=chip ? 0.97:0.91
                if y>=baseline-0.11 || baseline+0.11>1.105 { clearCaption=false }
            }
            return x<1.105*canvas && y<1.105
        }
        for aspect:Float in [0.5,0.85,1.0,1.12,1.3,1.48,316.0/202.0,2.0] {
            for i in -36...36 {
                for j in -4...4 {
                    let pose=face.dragged(dx:Float(i)*4,dy:Float(j)*44)
                    if max(pose.captionOpacity,pose.faceOpacity)<0.999 { legible=false }
                    let right=pose.labelCenter(1,aspect:aspect)
                    let left=pose.labelCenter(-1,aspect:aspect)
                    if abs(right.y-sin(pose.pitch)*0.12*ModelPose.meterScale(aspect:aspect,chip:true))>0.0001 {
                        centeredFace=false
                    }
                    if pose.faceOpacity>0 {
                        let width=ModelPose.meterSpan(aspect)*0.82*0.785*cos(pose.yaw)*ModelPose.meterScale(aspect:aspect,chip:true)
                        if right.x-left.x<=width { separated=false }
                    }
                    for chip in [true,false] {
                        if !checkBounds(pose,aspect,chip:chip) { fits=false }
                    }
                }
            }
        }
        expect(fits,"温度与功耗在不同窗口比例和旋转角度下都留在画面内")
        expect(legible,"斜角切换读数时至少一组保持清晰")
        expect(separated,"正面 CPU 和 GPU 的温度读数互不遮挡")
        expect(centeredFace,"温度文字跟随芯片表面，出现底部读数时不整体上移")
        expect(face.labelCenter(1,aspect:0.5)==face.labelCenter(1,aspect:1) &&
               ModelPose.meterScale(aspect:0.5,chip:false)==ModelPose.meterScale(aspect:1,chip:false),
               "窄高窗口里两种模型与正方形窗口按同一短边排布")
        expect(ModelPose.meterScale(aspect:316.0/202.0,chip:true)==1 &&
               ModelPose.meterScale(aspect:316.0/202.0,chip:false)==1,"菜单栏横拖和斜拖保留两种模型的原始倍率")
        var transitionsFit=true
        for aspect:Float in [0.88,1,1.3,1.6,2] {
            for tick in 0...100 {
                let split=Float(tick)/100
                for start in [angled,face.dragged(dx:120,dy:0),face.dragged(dx:115,dy:26),face.dragged(dx:70,dy:112)] {
                    for chip in [true,false] where !checkBounds(start.displayed(split:split),aspect,chip:chip,split:split) {
                        transitionsFit=false
                    }
                }
            }
        }
        expect(transitionsFit,"芯片和功耗表转正与展开详情时边框仍在画面内")
        expect(clearCaption,"正向读数与模型之间始终留有间隙，文字不被底部裁切")
        let model=MonitorModel()
        model.select(.power)
        model.rotation.angles.overview=angled
        let meter=model.rotation
        model.toggleDetail()
        expect(model.exploded,"功耗总表可打开分项")
        model.select(.power)
        expect(!model.exploded,"再点当前指标返回总表")
        expect(model.rotation.angles.overview==angled,"从功耗分项返回保留观察角度")
        expect(model.rotation === meter,"点同一指标返回时不重播切换动画")
        model.select(.temperature)
        expect(model.rotation.angles.overview==face,"切换到芯片时不沿用功耗表角度")
        expect(model.rotation.previous == .power && meter.angles.overview==angled,"旧模型退场时保持已旋转的视角")
        model.rotation.angles.overview=angled
        model.toggleDetail()
        model.toggleDetail()
        expect(!model.exploded && model.rotation.angles.overview==angled,"从探头详情返回保留观察角度")
        model.toggleDetail()
        expect(model.exploded,"温度详情可进入探头视图")
        model.append(s); model.append(point(3,20));model.append(point(4,20))
        expect(ChartScale(model.timeline,.power).mean==16.25,"按实际间隔加权")
        model.select(.memory);model.toggleDetail()
        expect(model.exploded && model.current?.swap==s.swap,"换页展开保持实时数据")
        model.scrub(0.75)
        model.append(point(5,26)); model.setVisible(false);model.setVisible(true)
        expect(model.inspected?.date==clock.addingTimeInterval(3) && model.timeline.count==3,"回看冻结时间轴，遮挡不退出回看")
        let memory=model.rotation
        model.select(.cpu)
        model.select(.fan)
        model.adjustingFan=true
        model.select(.memory)
        expect(!model.exploded && !model.adjustingFan && model.rotation !== memory &&
               model.selected == .memory && model.rotation.previous == .fan,"连续切换回原指标时以最后一次选择为准")
        expect(model.inspected?.date==clock.addingTimeInterval(3),"切换指标保持回看时刻")
        let settled=model.rotation
        model.live()
        expect(model.rotation === settled,"返回实时沿用当前模型")
        expect(model.current?[.power]==26 && model.duration==5,"返回实时，不丢新样本")
        model.append(point(14,25))
        expect(model.rotation === settled,"采样更新不触发切换")
        expect(model.history.count==1,"睡眠中断不补画虚构曲线")
    }
}
