import Foundation

struct RotorMotion {
    private(set) var phase: Float = 0
    private(set) var air: Float = 0
    private(set) var blur: Float = 0

    mutating func advance(rpm: Float, dt: Float, slow: Bool) {
        let revolutions = max(0,rpm) * max(0,dt) / (slow ? 7200 : 60)
        phase = (phase + revolutions * 2 * .pi).truncatingRemainder(dividingBy:2 * .pi)
        // The shortest repeat is one blade pitch. Reduce that texture as it goes
        // beyond Nyquist. The single index mark always follows the true phase.
        let pitches = revolutions * 27
        blur = min(0.71,max(0,pitches-0.44)*0.18)
        air = (air + revolutions/11).truncatingRemainder(dividingBy:1)
    }
}

enum ThermalPalette {
    static let stops:[SIMD3<Float>] = [
        .init(0.15,0.43,0.97),.init(0.18,0.86,0.83),.init(1,0.66,0.13),
        .init(1,0.30,0.045),.init(1,0.065,0.22)
    ]
    static func color(_ value: Float) -> SIMD3<Float> {
        guard value.isFinite else { return SIMD3(repeating:0.19) }
        let x=max(0,min(4,(value-25)/20))
        let i=min(3,Int(x))
        return stops[i]+(stops[i+1]-stops[i])*(x-Float(i))
    }
}

struct ModelPose: Equatable {
    static let maxTilt:Float=1.03
    static let fanStart=Self(pitch:0.24)
    static let openFloor:Float=0.56
    var yaw:Float=0
    var pitch:Float=0

    // Boards spin about the substrate normal. Instruments turn toward the
    // pointer, so both axes contribute to the angle away from the viewer.
    func dragged(dx:Float,dy:Float,board:Bool=false,openFan:Bool=false) -> Self {
        let x=yaw+dx*0.009, y=pitch+dy*0.007
        if board {
            return Self(yaw:x.remainder(dividingBy:2 * .pi),pitch:min(Self.maxTilt,max(0.01,y)))
        }
        return Self(yaw:x,pitch:y).frontLimited(openFan:openFan)
    }

    func frontLimited(openFan:Bool=false) -> Self {
        let y=openFan ? max(Self.openFloor,pitch):pitch
        let radius=hypot(yaw,y)
        if radius<=Self.maxTilt { return Self(yaw:yaw,pitch:y) }
        let ratio=Self.maxTilt/radius
        if openFan && y*ratio<Self.openFloor {
            let span=sqrt(Self.maxTilt*Self.maxTilt-Self.openFloor*Self.openFloor)
            return Self(yaw:yaw<0 ? -span:span,pitch:Self.openFloor)
        }
        return Self(yaw:yaw*ratio,pitch:y*ratio)
    }

    var openedFan:Self {
        Self(yaw:yaw,pitch:0.92+pitch-Self.fanStart.pitch).frontLimited(openFan:true)
    }

    func toward(_ target:Self,amount:Float) -> Self {
        if amount<=0 { return self }
        if amount>=1 { return target }
        return Self(yaw:yaw+(target.yaw-yaw)*amount,pitch:pitch+(target.pitch-pitch)*amount)
    }

    private static func remainingTurn(_ split:Float) -> Float {
        let a=max(0,min(1,split*1.35))
        return 1-a*a*(3-2*a)
    }

    // Face the viewer while the detail panel is open. Preserve the inspection angle.
    func displayed(split:Float) -> Self {
        let fraction=Self.remainingTurn(split)
        return Self(yaw:yaw*fraction,pitch:pitch*fraction)
    }
    var caption:Float {
        let x=min(1,max(0,(0.82-cos(yaw)*cos(pitch))/0.23))
        return x*x*(3-2*x)
    }

    // Make the upright caption legible before the face labels fade away.
    var captionOpacity: Float { min(1,max(0,(caption-0.28)/0.18)) }
    var faceOpacity: Float { 1-min(1,max(0,(caption-0.46)/0.18)) }

    // The renderer already normalizes both axes to the shorter viewport edge.
    static func meterSpan(_ aspect:Float) -> Float { min(1.48,max(1,aspect)) }

    // Fit all permitted rotations at once. Only the viewport and detail animation
    // change magnification. The rounded housing matches instrumentFace in Metal.
    static func meterScale(aspect:Float, chip:Bool, split:Float=0) -> Float {
        let canvas=max(1,aspect)
        let span=meterSpan(aspect)
        let sx=chip ? span*0.82 : span+(canvas*1.044-span)*split
        let sy:Float=chip ? 0.94 : 1+0.60*split
        let radius:Float=chip ? 0.126:0.187
        let w=sx*((chip ? 1.09:1.025)-radius)
        let h=sy*((chip ? 0.883:0.624)-radius)
        let depth:Float=chip ? 0.12:0.19
        let tilt=maxTilt*remainingTurn(split)
        // Bound the rectangular core and the elliptical corner separately.
        let reach=h*sin(tilt)+depth*cos(tilt)
        let halfWidth=hypot(w,reach)+radius*max(sx,sy*sin(tilt))
        // Let the upright reading clear the rim before the chip fills the detail view.
        return min(chip ? 1+0.14*split*split:1,1.09*canvas/halfWidth)
    }

    func labelCenter(_ side:Float,aspect:Float,split:Float=0) -> SIMD2<Float> {
        let x=side*0.43*Self.meterSpan(aspect)*0.82
        let center=SIMD2<Float>(cos(yaw)*x+sin(yaw)*cos(pitch)*0.12,sin(pitch)*0.12)
        return center*Self.meterScale(aspect:aspect,chip:true,split:split)
    }
}
