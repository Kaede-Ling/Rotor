import AppKit
import SwiftUI

// Snapshot only the local QA window. Share a single hardware reading across all six views.
@MainActor @main struct Gallery {
    static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let scenes:[Metric] = [.memory,.temperature,.power,.memory,.temperature,.power]
        let models=scenes.enumerated().map { i,key -> MonitorModel in
            let m=MonitorModel()
            m.select(key)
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
        let samples=MonitorModel()
        samples.onRead={ s in for m in models { m.append(s) } }
        samples.start()
        let output=CommandLine.arguments[1]
        DispatchQueue.main.asyncAfter(deadline:.now()+6.4) { for m in models.suffix(3) { m.toggleDetail() } }
        DispatchQueue.main.asyncAfter(deadline:.now()+8.5) {
            let p=Process()
            p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            p.arguments=["-x","-o","-l",String(w.windowNumber),output]
            do { try p.run();p.waitUntilExit() } catch { print(error) }
            samples.stop()
            w.orderOut(nil)
            NSApp.terminate(nil)
        }
        app.run()
    }
}
