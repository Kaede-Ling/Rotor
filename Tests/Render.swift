import AppKit
import Metal

@main struct Render {
 static func main() throws {
    let args=CommandLine.arguments
    let n=Int(args[2])!
    let width=args.count>7 ? Int(args[7])! : n
    let device=MTLCreateSystemDefaultDevice()!
    let shader=try String(contentsOfFile:"Sources/Optics.metal", encoding:.utf8)
    let lib=try device.makeLibrary(source:shader,options:nil)
    let desc=MTLRenderPipelineDescriptor()
    desc.vertexFunction=lib.makeFunction(name:"cover")
    desc.fragmentFunction=lib.makeFunction(name:"shade")
    desc.colorAttachments[0].pixelFormat = .rgba8Unorm
    let state=try device.makeRenderPipelineState(descriptor:desc)
    let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:width,height:n,mipmapped:false)
    td.usage = [.renderTarget,.shaderRead]
    td.storageMode = .shared
    let tex=device.makeTexture(descriptor:td)!
    let pass=MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture=tex
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let cmd=device.makeCommandQueue()!.makeCommandBuffer()!
    let enc=cmd.makeRenderCommandEncoder(descriptor:pass)!
    enc.setRenderPipelineState(state)
    var p=[Float(width), Float(n), 2, 1] + args[3...6].map{Float($0)!} + [0.204,0.5,0.44,0.48,0.79,0.27,0.1,0.2,15,0,0,1,0.21,0.91,0.86,1]
    p += (0..<64).map { Float((17*$0+16)%73)/100 }
    let graphics=args[6]=="4"
    p += [23,42,3,2, 0.27,0.52,0.53,7, 1,1,0,0]
    p += graphics ? [0,10,987,0, 0,10,987,0, 0,0,0,0] : [10,5,1,0.14, 0,5,0,0.5, 5,5,0,0.2]
    p += [Float](repeating:0,count:20)
    p[16]=73.8; p[17]=60.2
    let initial=ModelPose(yaw:p[4],pitch:p[5])
    let pose:ModelPose
    switch args[6] {
    case "0": pose=initial.frontLimited().toward(initial.openedFan,amount:p[6])
    case "1","2": pose=initial.frontLimited().displayed(split:p[6])
    default: pose=initial.toward(ModelPose(),amount:p[6])
    }
    p[4]=pose.yaw; p[5]=pose.pitch
    if args[6]=="1" || args[6]=="2" {
        p[98]=ModelPose.meterScale(aspect:Float(width)/Float(n),chip:args[6]=="1",split:p[6])
        p[99]=pose.caption
    }
    if args.count>8 { p[18]=Float(args[8])! }
    if args.count>9 { p[10]=Float(args[9])!/100 }
    if args.count>10 { p[14]=Float(args[10])! }
    if args.count>11 { p[15]=Float(args[11])! }
    p[96]=0.58; p[97]=0.47
    if args[6]=="1" {
        p[20]=1; p[21]=0.43; p[22]=0.092
        p[24]=0.84; p[25]=0.70; p[26]=0.22
    }
    p.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length:$0.count,index:0) }
    enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
    enc.endEncoding()
    cmd.commit();cmd.waitUntilCompleted()
    if let error = cmd.error { throw error }
    let im=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32)!
    tex.getBytes(im.bitmapData!,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,n),mipmapLevel:0)
    try im.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:args[1]))
    print("GPU \((cmd.gpuEndTime-cmd.gpuStartTime)*1000) ms")
 }
}
