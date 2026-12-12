import AppKit
import MetalKit
import Combine
import SwiftUI

extension Metric {
    var light: SIMD3<Float> {
        [SIMD3(0.19,0.91,0.84), SIMD3(1,0.52,0.37), SIMD3(1,0.76,0.31),
         SIMD3(0.31,0.71,1), SIMD3(0.73,0.56,1), SIMD3(0.24,0.85,1)][id]
    }
    func color(_ dark: Bool) -> Color {
        let c = dark ? light : [SIMD3<Float>(0,0.46,0.42), SIMD3(0.77,0.24,0.13),
            SIMD3(0.66,0.39,0), SIMD3(0.02,0.39,0.77), SIMD3(0.43,0.26,0.78),
            SIMD3(0.02,0.42,0.59)][id]
        return Color(red:Double(c.x),green:Double(c.y),blue:Double(c.z))
    }
}

struct Instrument: NSViewRepresentable {
    @ObservedObject var model: MonitorModel
    let rotation:ModelRotation
    let split:Float
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    func makeNSView(context: Context) -> Stage {
        Stage(model:model,rotation:rotation)
    }
    func updateNSView(_ view: Stage, context: Context) {
        view.show(split:split, reduceMotion: reduceMotion)
    }
    static func dismantleNSView(_ view: Stage, coordinator: ()) { view.retire() }
}

final class Stage: MTKView {
    // Both windows and all transitions share a single compiled shader and queue.
    private static let deviceForRendering = MTLCreateSystemDefaultDevice()
    private static let queue = deviceForRendering?.makeCommandQueue()
    private static let pipeline: MTLRenderPipelineState? = {
        guard let device=deviceForRendering,
              let path=Bundle.main.url(forResource:"Optics",withExtension:"metal") else { return nil }
        do {
            let library=try device.makeLibrary(source:String(contentsOf:path,encoding:.utf8),options:nil)
            let desc=MTLRenderPipelineDescriptor()
            desc.vertexFunction=library.makeFunction(name:"cover")
            desc.fragmentFunction=library.makeFunction(name:"shade")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try device.makeRenderPipelineState(descriptor:desc)
        } catch { NSLog("Rotor: %@",error.localizedDescription); return nil }
    }()
    private let rotation:ModelRotation
    private var active:Bool { model?.rotation === rotation }
    private var scene:Int { rotation.metric.scene }
    private var params = [Float](repeating: 0, count: 132)
    private var last: CFTimeInterval = 0
    private var split: Float = 0, time: Float = 0
    private var motion = RotorMotion()
    private var rpm: Float = 0
    private var lastPointer: NSPoint?
    private var slow = true, freeze = false, reduced = false
    private var moved = false
    private var angles=ModelAngles(.fan)
    private var poseUpdates:AnyCancellable?
    private var restingFPS=30
    private var isMeter:Bool { scene == Metric.temperature.id || scene == Metric.power.id }
    private var flows = [Float](repeating:0,count:2)
    private weak var model: MonitorModel?
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    init(model:MonitorModel,rotation:ModelRotation) {
        self.model=model
        self.rotation=rotation
        super.init(frame:.zero,device:Self.deviceForRendering)
        isPaused = true
        preferredFramesPerSecond = 30
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColorMake(0,0,0,0)
        layer?.isOpaque = false
        framebufferOnly = true
        if Self.pipeline == nil || Self.queue == nil { failure() }
        poseUpdates=rotation.$angles.removeDuplicates().sink { [weak self] angles in
            guard let self else { return }
            self.angles=angles
            if self.active && (self.isPaused || self.lastPointer == nil) &&
                self.window?.occlusionState.contains(.visible)==true { self.draw() }
        }
    }
    required init(coder: NSCoder) { fatalError() }
    private func failure() {
        let message = NSTextField(labelWithString: "无法显示模型，仍可查看实时读数")
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        NSLayoutConstraint.activate([message.centerXAnchor.constraint(equalTo:centerXAnchor),
                                     message.centerYAnchor.constraint(equalTo:centerYAnchor)])
    }
    private var rotatable: Bool { split==0 || (scene == Metric.fan.id && split==1) }
    override func resetCursorRects() {
        addCursorRect(bounds,cursor:rotatable ? .openHand : .pointingHand)
    }
    override func mouseDown(with event: NSEvent) {
        guard active else { return }
        lastPointer=event.locationInWindow
        moved=false
        (rotatable ? NSCursor.closedHand : NSCursor.pointingHand).push()
    }
    override func mouseDragged(with event: NSEvent) {
        guard active, let previous=lastPointer else { return }
        let point=event.locationInWindow
        let dx=Float(point.x-previous.x), dy=Float(point.y-previous.y)
        if !moved && dx*dx+dy*dy<16 { return }
        moved=true
        // Consume overshoot at the limit so reversing direction responds immediately.
        lastPointer=point
        guard rotatable else { return }
        if preferredFramesPerSecond<60 { preferredFramesPerSecond=60 }
        rotation.angles.drag(rotation.metric,dx:dx,dy:dy,expanded:split==1)
    }
    func retire() {
        isPaused=true
        poseUpdates=nil
        releaseCursor()
    }
    private func releaseCursor() {
        guard lastPointer != nil else { return }
        lastPointer=nil
        NSCursor.pop()
    }
    override func mouseUp(with event: NSEvent) {
        guard lastPointer != nil else { return }
        releaseCursor()
        guard active else { return }
        if moved {
            preferredFramesPerSecond=restingFPS
            if !isPaused { draw() }
        } else { model?.toggleDetail() }
    }
    func show(split:Float, reduceMotion:Bool) {
        guard let model, active else { retire(); return }
        let key=rotation.metric, sample=model.current
        let wasRotatable=rotatable
        slow = model.slow
        freeze = model.inspected != nil
        self.split=split
        reduced = reduceMotion
        if wasRotatable != rotatable { window?.invalidateCursorRects(for:self) }
        func number(_ value: Double?, _ denominator: Double=1) -> Float {
            guard let value, denominator>0 else { return -1 }
            return Float(value/denominator)
        }
        rpm = max(0, number(sample?[.fan]))
        params[7] = Float(scene)
        params[8] = number(sample?[.fan],sample?.limit ?? 0)
        params[9] = number(sample?[.temperature],100)
        params[10] = sample?[.power].map { Float(($0*10).rounded(.toNearestOrEven)/1000) } ?? -1
        params[11] = number(sample?[.gpu],100)
        params[12] = number(sample?[.memory],100)
        params[13] = number(sample?.compressed,Sample.capacity)
        if params[14]<=0 { flows[0]=0 }
        if params[15]<=0 { flows[1]=0 }
        params[14] = number(sample?.incoming)
        params[15] = number(sample?.outgoing)
        let cores = sample?.cores ?? []
        params[16] = key == .temperature ? sample?.cpuPeak?.value ?? -1 : -1
        params[17] = key == .temperature ? sample?.gpuPeak?.value ?? -1 : -1
        let color = key.light
        params[20] = color.x; params[21] = color.y; params[22] = color.z
        params[23] = max(0,number(sample?[.cpu],100))
        for i in 0..<64 { params[24+i] = i<cores.count ? cores[i] : -1 }
        if key == .temperature {
            let left=ThermalPalette.color(sample?.cpuPeak?.value ?? .nan)
            let right=ThermalPalette.color(sample?.gpuPeak?.value ?? .nan)
            params[20]=left.x; params[21]=left.y; params[22]=left.z
            params[24]=right.x; params[25]=right.y; params[26]=right.z
        }
        if let sample {
            let cpu=sample.topology.cpu, gpu=sample.topology.gpu
            params[90]=Float(cpu.count<=8 ? cpu.count:0)
            params[91]=Float(gpu.count<=8 ? gpu.count:0)
            params[92]=number(sample.tiler,100); params[93]=number(sample.renderer,100)
            params[94]=number(sample.swap,sample.swapTotal ?? 0)
            params[95]=Float(sample.busiest ?? -1)
            if key == .cpu {
                var k=0
                for (i,g) in cpu.prefix(8).enumerated() {
                    params[100+i*4]=Float(k); params[101+i*4]=Float(g.ids.count)
                    params[102+i*4]=g.superCore ? 1 : g.name=="能效核" ? -1 : 0
                    params[103+i*4]=number(g.usage(cores),100)
                    for id in g.ids where k<64 {
                        params[24+k]=cores.indices.contains(id) ? cores[id] : -1
                        if id==sample.busiest { params[95]=Float(k) }
                        k+=1
                    }
                }
            }
            if key == .gpu {
                for (i,g) in gpu.prefix(8).enumerated() {
                    params[100+i*4]=0; params[101+i*4]=Float(sample.topology.slots)
                    params[102+i*4]=Float(g); params[103+i*4]=0
                }
            }
        }
        let maxFPS = window?.screen?.maximumFramesPerSecond ?? 60
        let fps = split>0 && split<1 ? 60 : key == .fan && !slow ? min(120,max(60,maxFPS)) :
            (key == .temperature || key == .power ? 15 : 30)
        restingFPS=fps
        let activeFPS=lastPointer != nil && moved ? max(60,fps):fps
        if preferredFramesPerSecond != activeFPS { preferredFramesPerSecond=activeFPS }
        refreshVisibility()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self,name:NSWindow.didChangeOcclusionStateNotification,object:nil)
        if let window {
            NotificationCenter.default.addObserver(self,selector:#selector(refreshVisibility),
                name:NSWindow.didChangeOcclusionStateNotification,object:window)
        }
        refreshVisibility()
    }
    @objc private func refreshVisibility() {
        let onScreen=window?.occlusionState.contains(.visible)==true
        guard active, model?.visible==true, onScreen else { isPaused=true; return }
        let wasPaused=isPaused
        isPaused = reduced || freeze
        // A newly mounted layer needs a frame before its first display-link tick.
        if (wasPaused || isPaused) && drawableSize.width>0 && drawableSize.height>0 { draw() }
    }
    override func layout() {
        super.layout()
        if active, model?.visible==true, window?.occlusionState.contains(.visible)==true,
           drawableSize.width>0, drawableSize.height>0,
           params[0] != Float(drawableSize.width) || params[1] != Float(drawableSize.height) { draw() }
    }
    override func draw(_ rect: NSRect) {
        guard active else { isPaused=true; return }
        let key=rotation.metric
        guard let pipeline=Self.pipeline, let queue=Self.queue, let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable, let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        let now = CACurrentMediaTime()
        let dt:Float = last>0 && now-last<0.5 ? Float(now-last) : 1/Float(preferredFramesPerSecond)
        last = now
        if !freeze && !reduced {
            time += dt
            for i in 0...1 where scene == Metric.memory.id && (params[14+i]>0) {
                flows[i] = (flows[i]+dt*(1.20+min(1.2,0.23*log2(1+params[14+i])))).truncatingRemainder(dividingBy:1)
            }
            if scene == Metric.fan.id { motion.advance(rpm:rpm,dt:dt,slow:slow) }
        }
        params[18] = freeze || reduced ? 0 : motion.blur
        params[96] = freeze || reduced ? 0.5 : flows[0]
        params[97] = freeze || reduced ? 0.5 : flows[1]
        params[0] = Float(drawableSize.width); params[1] = Float(drawableSize.height)
        params[2] = time; params[3] = motion.phase; params[19] = motion.air
        let pose=angles.visible(key,split:split)
        params[4]=pose.yaw
        params[5]=pose.pitch
        if isMeter {
            params[98]=ModelPose.meterScale(aspect:params[0]/max(1,params[1]),chip:key == .temperature,split:split)
            params[99]=pose.caption
        }
        params[6] = split
        enc.setRenderPipelineState(pipeline)
        params.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length:$0.count, index:0) }
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
