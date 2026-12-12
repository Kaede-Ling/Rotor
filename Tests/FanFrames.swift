import AVFoundation
import Metal

// Render the actual fan shader at a controlled speed and check that temporal
// aliasing does not remove all motion, including at exact blade-pitch multiples.
@main struct FanFrames {
    static func main() throws {
        let output=URL(fileURLWithPath:CommandLine.arguments[1])
        let n=640
        let dev=MTLCreateSystemDefaultDevice()!
        let library=try dev.makeLibrary(source:String(contentsOfFile:"Sources/Optics.metal",encoding:.utf8),options:nil)
        let desc=MTLRenderPipelineDescriptor()
        desc.vertexFunction=library.makeFunction(name:"cover")
        desc.fragmentFunction=library.makeFunction(name:"shade")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline=try dev.makeRenderPipelineState(descriptor:desc)
        let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:n,height:n,mipmapped:false)
        td.storageMode = .shared
        td.usage = [.renderTarget]
        let tex=dev.makeTexture(descriptor:td)!
        let queue=dev.makeCommandQueue()!
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        var p=[Float](repeating:0,count:132)
        p[0]=Float(n);p[1]=Float(n);p[4]=ModelPose.fanStart.yaw;p[5]=ModelPose.fanStart.pitch
        p[8]=1000.0/4900
        p[20]=0.19;p[21]=0.91;p[22]=0.84
        func render(_ rotor:RotorMotion) {
            p[3]=rotor.phase; p[18]=rotor.blur; p[19]=rotor.air
            let cmd=queue.makeCommandBuffer()!, enc=cmd.makeRenderCommandEncoder(descriptor:pass)!
            enc.setRenderPipelineState(pipeline)
            p.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            precondition(cmd.status == .completed)
        }
        // Freeze the impeller. A horizontal drag must change the projected
        // silhouette, not just spin the circular engraving under the pointer.
        func outline(_ pose:ModelPose,split:Float) -> (span:Int,center:Int) {
            p[4]=pose.yaw; p[5]=pose.pitch; p[6]=split
            render(RotorMotion())
            var pixels=[UInt8](repeating:0,count:n*n*4)
            pixels.withUnsafeMutableBytes {
                tex.getBytes($0.baseAddress!,bytesPerRow:n*4,from:MTLRegionMake2D(0,0,n,n),mipmapLevel:0)
            }
            let solid=(0..<n).filter { pixels[(180*n+$0)*4+3] > 225 }
            return (solid.last!-solid.first!,solid.first!+solid.last!-n)
        }
        let initial=ModelPose.fanStart
        for split:Float in [0,1] {
            let start=split==0 ? initial:initial.openedFan
            let left=outline(start.dragged(dx:-90,dy:0,openFan:split==1),split:split)
            let right=outline(start.dragged(dx:90,dy:0,openFan:split==1),split:split)
            let straight=outline(start,split:split)
            print("fan silhouette",split,left,straight,right)
            precondition(left.center*right.center<0 && abs(left.center-right.center)>40,
                         "Dragging must reveal opposite sides of the housing")
            if split==0 { precondition(max(left.span,right.span)<straight.span-65) }
        }
        p[4]=initial.yaw; p[5]=initial.pitch; p[6]=0
        for fps in [60,75,120,150] {
            var rotor=RotorMotion()
            var last=[UInt8](repeating:0,count:n*n*4)
            var pixels=last
            var minDelta=Double.infinity
            for frame in 0..<12 {
                rotor.advance(rpm:1000,dt:1/Float(fps),slow:false)
                render(rotor)
                pixels.withUnsafeMutableBytes {
                    tex.getBytes($0.baseAddress!,bytesPerRow:n*4,from:MTLRegionMake2D(0,0,n,n),mipmapLevel:0)
                }
                if frame>0 {
                    var sample=0, changed=0
                    for y in stride(from:80,to:560,by:3) {
                        for x in stride(from:80,to:560,by:3) {
                            let d=(x-320)*(x-320)+(y-320)*(y-320)
                            if d<120*120 || d>209*209 { continue }
                            let i=(y*n+x)*4+1
                            sample+=1
                            if abs(Int(pixels[i])-Int(last[i]))>=6 { changed+=1 }
                        }
                    }
                    minDelta=min(minDelta,Double(changed)/Double(sample))
                }
                swap(&last,&pixels)
            }
            print("\(fps) fps, minimum changing fraction \(minDelta)")
            precondition(minDelta>0.05,"Repeated blade texture lost motion")
        }
        let writer=try AVAssetWriter(outputURL:output,fileType:.mp4)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:n,AVVideoHeightKey:n,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:6_000_000]])
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:n,kCVPixelBufferHeightKey as String:n])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        var rotor=RotorMotion()
        for i in 0..<240 {
            while !input.isReadyForMoreMediaData {
                precondition(writer.status == .writing)
                Thread.sleep(forTimeInterval:0.002)
            }
            autoreleasepool {
                rotor.advance(rpm:1000,dt:1/60,slow:false)
                render(rotor)
                var next:CVPixelBuffer?
                precondition(CVPixelBufferPoolCreatePixelBuffer(nil,adaptor.pixelBufferPool!,&next)==kCVReturnSuccess)
                let buffer=next!
                CVPixelBufferLockBaseAddress(buffer,[])
                let mem=CVPixelBufferGetBaseAddress(buffer)!, row=CVPixelBufferGetBytesPerRow(buffer)
                tex.getBytes(mem,bytesPerRow:row,from:MTLRegionMake2D(0,0,n,n),mipmapLevel:0)
                let b=mem.assumingMemoryBound(to:UInt8.self)
                for y in 0..<n {
                    for x in 0..<n {
                        let o=y*row+x*4,a=255-Int(b[o+3])
                        b[o] &+= UInt8(a*43/255)
                        b[o+1] &+= UInt8(a*38/255)
                        b[o+2] &+= UInt8(a*21/255)
                        b[o+3]=255
                    }
                }
                CVPixelBufferUnlockBaseAddress(buffer,[])
                precondition(adaptor.append(buffer,withPresentationTime:CMTime(value:CMTimeValue(i),timescale:60)))
            }
        }
        input.markAsFinished()
        let done=DispatchSemaphore(value:0)
        writer.finishWriting { done.signal() }
        done.wait()
        if let issue=writer.error { throw issue }
        print("Video completed, 240 frames")
    }
}
