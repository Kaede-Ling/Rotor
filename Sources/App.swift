import AppKit
import Combine
import SwiftUI

@main
@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let model = MonitorModel()
    private var appearanceUpdates: AnyCancellable?
    var window: NSWindow!
    var symbol=""
    private var dismissingWindow=false
    private var waitingForFirstPanel=true
    private var exiting=false
    var item: NSStatusItem!
    let popover=NSPopover()
    static func main() {
        let application=NSApplication.shared
        let delegate=App()
        application.setActivationPolicy(.accessory)
        application.delegate=delegate
        withExtendedLifetime(delegate) { application.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu=NSMenu()
        let appMenu = NSMenu(title:"Rotor")
        appMenu.addItem(withTitle:"显示 Rotor",action:#selector(reveal),keyEquivalent:"0").target=self
        appMenu.addItem(withTitle:"隐藏 Rotor",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"退出 Rotor",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let root=menu.addItem(withTitle:"Rotor",action:nil,keyEquivalent:"")
        root.submenu=appMenu
        let windows=NSMenu(title:"窗口")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        menu.addItem(withTitle:"窗口",action:nil,keyEquivalent:"").submenu=windows
        NSApp.mainMenu=menu

        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView:Compact(model:model) { [weak self] in self?.reveal() })
        popover.contentSize=NSSize(width:344,height:474)
        item=NSStatusBar.system.statusItem(withLength:104)
        if let button=item.button {
            button.image=NSImage(systemSymbolName:"cpu",accessibilityDescription:"Rotor")
            button.imagePosition = .imageLeading
            button.font=NSFont.monospacedDigitSystemFont(ofSize:12, weight:.medium)
            button.target=self
            button.action = #selector(toggle)
            button.sendAction(on:[.leftMouseUp,.rightMouseUp])
            if let anchor=button.window {
                NotificationCenter.default.addObserver(self,selector:#selector(anchorMoved),
                    name:NSWindow.didMoveNotification,object:anchor)
            }
        }
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:950,height:710),
            styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],
            backing:.buffered,defer:false)
        window=w
        w.title="Rotor"
        w.animationBehavior = .utilityWindow
        w.identifier=NSUserInterfaceItemIdentifier("Rotor")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent=true
        w.titlebarSeparatorStyle = .none
        w.isReleasedWhenClosed=false
        w.isMovableByWindowBackground=false

        w.minSize=NSSize(width:824,height:626)
        w.center()
        w.setFrameAutosaveName("Rotor.Monitor")
        w.delegate=self
        // A status-item popover can inherit the menu bar's appearance instead
        // of the app's. Resolve the system choice for both surfaces together.
        appearanceUpdates = model.$appearance.combineLatest(NSApp.publisher(for: \.effectiveAppearance))
            .sink { [weak self] choice, system in
                let appearance: NSAppearance?
                switch choice {
                case .system: appearance = system
                case .light: appearance = NSAppearance(named: .aqua)
                case .dark: appearance = NSAppearance(named: .darkAqua)
                }
                self?.window.appearance = appearance
                self?.popover.appearance = appearance
            }
        model.onRead = { [weak self] s in
            guard let button=self?.item.button else { return }
            let available=self?.model.metrics ?? s.available
            let icon=available.contains(.fan) ? "fanblades.fill" : "cpu"
            if self?.symbol != icon {
                self?.symbol=icon
                button.image=NSImage(systemSymbolName:icon,accessibilityDescription:"Rotor")
            }
            let title = " " + [Metric.power,.temperature].compactMap { key in
                s[key].map { String(format:"%.0f",$0)+(key == .temperature ? "°" : "W") }
            }.joined(separator:"  ")
            button.title = title == " " ? " CPU " + Metric.cpu.label(s[.cpu]) : title
            button.toolTip="Rotor   " + available.map { s.title($0)+" "+$0.label(s[$0]) }.joined(separator:"   ")
            self?.presentOnLaunchIfReady()
        }
        model.fanControl.onFinish={ [weak self] confirmed in
            if self?.exiting==true {
                self?.exiting=false
                NSApp.reply(toApplicationShouldTerminate:confirmed)
            }
            if !confirmed {
                NSApp.activate(ignoringOtherApps:true)
                let alert=NSAlert()
                alert.alertStyle = .critical
                alert.messageText="未能确认风扇已恢复自动调速"
                alert.informativeText="风扇可能仍保持手动转速。请保存工作并重启 Mac，让系统重新接管散热。"
                alert.runModal()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),
            name:NSWorkspace.willSleepNotification,object:nil)
        model.start()
    }
    @objc private func anchorMoved(_ notification: Notification) {
        guard waitingForFirstPanel else { return }
        DispatchQueue.main.async { [weak self] in self?.presentOnLaunchIfReady() }
    }
    private func presentOnLaunchIfReady() {
        // AppKit initially parks the status item just outside the display.
        guard waitingForFirstPanel, !symbol.isEmpty,
              let anchor=item.button?.window, let screen=anchor.screen,
              anchor.frame.height>0, screen.frame.intersects(anchor.frame) else { return }
        NSApp.activate(ignoringOtherApps:true)
        showCompact()
    }
    @objc func toggle() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control)==true {
            let menu=NSMenu()
            menu.addItem(withTitle:"显示 Rotor",action:#selector(reveal),keyEquivalent:"").target=self
            if model.fanControl.running {
                menu.addItem(withTitle:"恢复自动调速",action:#selector(restoreFan),keyEquivalent:"").target=self
            }
            menu.addItem(withTitle:"退出 Rotor",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
            item.menu=menu
            item.button?.performClick(nil)
            item.menu=nil
        } else if popover.isShown {
            popover.performClose(nil)
        } else { showCompact() }
    }
    func showCompact() {
        guard let button=item.button else { return }
        waitingForFirstPanel=false
        guard !popover.isShown else { return }
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if window.isVisible && !model.pinned { hideDashboard() }
        model.setVisible(true)
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        model.setVisible(popover.isShown || window.occlusionState.contains(.visible))
    }
    func popoverDidClose(_ notification:Notification) {
        guard !popover.isShown else { return }
        if !window.isVisible { model.live() }
        model.setVisible(window.occlusionState.contains(.visible))
    }
    private func hideDashboard() {
        guard !dismissingWindow else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.orderOut(nil)
            return
        }
        dismissingWindow=true
        NSAnimationContext.runAnimationGroup { context in
            context.duration=0.16
            window.animator().alphaValue=0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.dismissingWindow else { return }
                self.window.orderOut(nil)
                self.window.alphaValue=1
                self.dismissingWindow=false
            }
        }
    }
    private func collapse() {
        hideDashboard()
        showCompact()
    }
    @objc func reveal() {
        waitingForFirstPanel=false
        if !(window.contentView is NSHostingView<Dashboard>) {
            window.contentView=NSHostingView(rootView:Dashboard(model:model,collapse:{ [weak self] in self?.collapse() }))
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps:true)
        let animate=(!window.isVisible || dismissingWindow) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        dismissingWindow=false
        window.alphaValue=animate ? 0 : 1
        window.makeKeyAndOrderFront(nil)
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration=0.2
                window.animator().alphaValue=1
            }
        }
        if popover.isShown { popover.performClose(nil) }
        model.setVisible(true)
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.setVisible(popover.isShown || window.occlusionState.contains(.visible))
    }
    func windowWillClose(_ notification: Notification) { model.live(); model.setVisible(popover.isShown) }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if !popover.isShown { showCompact() }; return false
    }
    @objc private func restoreFan() { model.fanControl.restore() }
    @objc private func sleeping() { model.fanControl.restore() }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard model.fanControl.running else { return .terminateNow }
        exiting=true
        model.fanControl.restore()
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.fanControl.restore()
        model.stop()
    }
}
