import AppKit
import SwiftUI

// Snapshot only the local QA window. Share a single hardware reading across all six views.
@MainActor @main struct Gallery {
    static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        // Synthetic layouts exercise device capabilities without overriding the live sampler.
        let models=(0..<6).map { i -> MonitorModel in
            let m=MonitorModel()
            var a=Reading()
            a.count=i==0 ? 8:32
            a.fanCount=i==0 || i==4 ? 0:2
            a.fans.0=1479; a.fans.1=1731; a.rpm=a.fanCount>0 ? 1731:.nan
            a.limit=4200; a.watts=i==4 ? .nan:22; a.gpu=52
            a.hottest=62; a.probes=2; a.keys.0=0x54653035; a.temperatures.0=62; a.keys.1=0x5467304c; a.temperatures.1=54
            a.used=30; a.compressed=6; a.tiler=31; a.renderer=42
            var b=a
            withUnsafeMutableBytes(of:&b.busy) { data in
                for idx in 0..<32 { data.bindMemory(to:UInt32.self)[idx]=UInt32(13+idx*7%74) }
            }
            withUnsafeMutableBytes(of:&b.total) { data in
                for idx in 0..<32 { data.bindMemory(to:UInt32.self)[idx]=100 }
            }
            var t=Topology()
            if i != 5 {
                for id in 0..<(Int(a.count)/4) {
                    t.cpu.append(Cluster(id:id,name:id==0 ? "能效核":"性能核",ids:Array(id*4..<(id+1)*4),superCore:false))
                }
            }
            if i != 4 { t.gpu=Array(repeating:987,count:4); t.slots=10; t.gpuCores=32 }
            m.append(Sample(b,last:a,interval:1,date:Date(),topology:t))
            m.select([Metric.cpu,.cpu,.gpu,.fan,.gpu,.cpu][i])
            if i != 3 { m.toggleDetail() }
            return m
        }
        let wall=VStack(spacing:18) {
            ForEach(0..<2,id:\.self) { row in
                HStack(spacing:18) {
                    ForEach(0..<3,id:\.self) { column in
                        Compact(model:models[row*3+column],expand:{})
                            .background(.regularMaterial)
                            .clipShape(RoundedRectangle(cornerRadius:24,style:.continuous))
                            .overlay(RoundedRectangle(cornerRadius:24,style:.continuous).strokeBorder(.white.opacity(0.2)))
                            .environment(\.colorScheme,(row+column)%2==0 ? .dark : .light)
                            .shadow(color:.black.opacity(0.16),radius:7,y:4)
                    }
                }
            }
        }.padding(18).background(LinearGradient(colors:[Color(red:0.09,green:0.13,blue:0.18),
             Color(red:0.25,green:0.34,blue:0.45)],startPoint:.topLeading,endPoint:.bottomTrailing))
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1104,height:1002),styleMask:.borderless,backing:.buffered,defer:false)
        w.contentView=NSHostingView(rootView:wall)
        w.center()
        w.orderFrontRegardless()
        let output=CommandLine.arguments[1]
        DispatchQueue.main.asyncAfter(deadline:.now()+1.7) {
            let p=Process()
            p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            p.arguments=["-x","-o","-l",String(w.windowNumber),output]
            do { try p.run();p.waitUntilExit() } catch { print(error) }
            w.orderOut(nil)
            NSApp.terminate(nil)
        }
        app.run()
    }
}
