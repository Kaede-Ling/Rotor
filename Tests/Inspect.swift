import Foundation
@main struct Inspect {
    static func main() {
        let s=Sampler().next()
        print(s.topology, s.renderer as Any, s.tiler as Any)
        print(s.probes.count, s.probes.filter { $0.cpu }.count, s.hottest?.name ?? "nil", s[.temperature] as Any)
    }
}
