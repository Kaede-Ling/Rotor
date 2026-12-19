import AppKit
import Combine
import SwiftUI

@main
@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let model = MonitorModel()
    private var appearanceUpdates: AnyCancellable?
    private var menuBarUpdates: AnyCancellable?
    private var menuBarPanel: NSPanel?
    private let menuBarFont = NSFont.monospacedDigitSystemFont(ofSize:12, weight:.medium)
    var window: NSWindow!
    private var symbol: String?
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
        appMenu.addItem(withTitle:"自定义菜单栏…",action:#selector(customizeMenuBar),keyEquivalent:",").target=self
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
        item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        if let button=item.button {
            symbol = Metric.cpu.icon
            button.image = NSImage(systemSymbolName:Metric.cpu.icon, accessibilityDescription:"Rotor")
            button.font = menuBarFont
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
                self?.menuBarPanel?.appearance = appearance
            }
        model.onCustomizeMenuBar = { [weak self] in self?.customizeMenuBar() }
        model.onRead = { [weak self] sample in
            guard let self else { return }
            self.updateMenuBar(self.model.menuBar, sample:sample)
            self.presentOnLaunchIfReady()
        }
        menuBarUpdates = model.$menuBar.sink { [weak self] layout in
            guard let self, let sample = self.model.history.last else { return }
            self.updateMenuBar(layout, sample:sample)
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
    private func updateMenuBar(_ layout: MenuBarLayout, sample: Sample) {
        guard let button = item.button else { return }
        let available = model.metrics
        let content = layout.content(for: sample, available: available)
        if symbol != content.icon {
            symbol = content.icon
            button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        }
        button.imagePosition = symbol == nil ? .noImage : (content.title.isEmpty ? .imageOnly : .imageLeading)
        button.title = content.title.isEmpty || symbol == nil ? content.title : " " + content.title
        // Reserve the full digit count so changing readings don't shift nearby items.
        let widest = layout.selected(in:available).map { key in
            switch key {
            case .power: "2000W"
            case .temperature: "100°"
            case .fan: "20000 RPM"
            case .cpu, .gpu, .memory: key.name + " 100%"
            }
        }.joined(separator:"  ")
        let width = (widest as NSString).size(withAttributes:[.font:menuBarFont]).width
        let length = content.title.isEmpty ? NSStatusItem.squareLength :
            ceil(width) + (button.image.map { $0.size.width + 8 } ?? 0)
        if item.length != length { item.length = length }
        button.toolTip = "Rotor   " + available.map { sample.title($0)+" "+$0.label(sample[$0]) }.joined(separator:"   ")
        button.setAccessibilityLabel("Rotor")
        button.setAccessibilityValue(content.title)
    }
    @objc private func customizeMenuBar() {
        waitingForFirstPanel = false
        if popover.isShown { popover.performClose(nil) }
        if menuBarPanel == nil {
            let controller = NSHostingController(rootView:MenuBarSettings(model:model))
            let panel = NSPanel(contentViewController:controller)
            panel.styleMask = [.titled, .closable]
            panel.setContentSize(controller.view.fittingSize)
            panel.isFloatingPanel = true
            panel.title = "自定义菜单栏"
            panel.appearance = window.appearance
            panel.isReleasedWhenClosed = false
            panel.center()
            menuBarPanel = panel
        }
        NSApp.activate(ignoringOtherApps:true)
        menuBarPanel?.makeKeyAndOrderFront(nil)
    }
    @objc private func anchorMoved(_ notification: Notification) {
        guard waitingForFirstPanel else { return }
        DispatchQueue.main.async { [weak self] in self?.presentOnLaunchIfReady() }
    }
    private var hasMenuBarAnchor: Bool {
        guard item.isVisible, let anchor = item.button?.window, let screen = anchor.screen else { return false }
        return !anchor.frame.isEmpty && screen.frame.intersects(anchor.frame)
    }
    private func presentOnLaunchIfReady() {
        // AppKit initially parks the status item just outside the display.
        guard waitingForFirstPanel, !model.history.isEmpty, hasMenuBarAnchor else { return }
        NSApp.activate(ignoringOtherApps:true)
        showCompact()
    }
    @objc func toggle() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control)==true {
            let menu=NSMenu()
            menu.addItem(withTitle:"显示 Rotor",action:#selector(reveal),keyEquivalent:"").target=self
            menu.addItem(withTitle:"自定义菜单栏…",action:#selector(customizeMenuBar),keyEquivalent:"").target=self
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
    func showCompact(collapseWindow: Bool = false) {
        waitingForFirstPanel=false
        // A crowded menu bar may hide the whole item. Keep the dashboard reachable
        // on reopen, and never hide it until AppKit actually presents the popover.
        guard hasMenuBarAnchor, let button=item.button else { reveal(); return }
        if !popover.isShown {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        }
        guard popover.isShown else { reveal(); return }
        if window.isVisible && (collapseWindow || !model.pinned) { hideDashboard() }
        model.setVisible(true)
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
        showCompact(collapseWindow:true)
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
        guard !model.fanControl.prepareToQuit() else { return .terminateNow }
        exiting=true
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.fanControl.restore()
        model.stop()
    }
}
