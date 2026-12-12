import Foundation
import IOKit

struct Cluster: Equatable {
    let id: Int
    let name: String
    let ids: [Int]
    let superCore: Bool
    func usage(_ cores: [Float]) -> Double? {
        let v = ids.compactMap { cores.indices.contains($0) && cores[$0] >= 0 ? Double(cores[$0]) : nil }
        return v.isEmpty ? nil : 100*v.reduce(0,+)/Double(v.count)
    }
}

struct Topology {
    var cpu: [Cluster] = []
    var gpu: [Int] = []
    var gpuCores = 0
    var slots = 0

    static func property(_ d: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(d, key as CFString, nil, 0)?.takeRetainedValue()
    }
    struct Core {
        let id, die, group: Int
        let kind: UInt8
    }
    private struct Bank: Hashable { let die, group: Int }
    static func clusters(_ cores:[Core], count:Int, hasSuper:Bool) -> [Cluster] {
        guard cores.map(\.id).sorted()==Array(0..<count) else { return [] }
        let banks=Dictionary(grouping:cores) { Bank(die:$0.die, group:$0.group) }
        var result=[Cluster]()
        for bank in banks.keys.sorted(by:{ ($0.die,$0.group)<($1.die,$1.group) }) {
            guard let cores=banks[bank],let kind=cores.first?.kind,
                  cores.allSatisfy({$0.kind==kind}) else { return [] }
            let fast=kind==80 && hasSuper
            let name=fast ? "超级核" : kind==69 ? "能效核" : kind==77 || kind==80 ? "性能核" : "核心"
            result.append(Cluster(id:result.count,name:name,ids:cores.map(\.id).sorted(),superCore:fast))
        }
        return result.sorted { $0.superCore == $1.superCore ? $0.id<$1.id : $0.superCore }
    }
    static func discover(card: io_service_t) -> Topology {
        var result = Topology()
        let parent = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        if parent != 0 {
            defer { IOObjectRelease(parent) }
            var iterator: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(parent, kIODeviceTreePlane, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var cores = [Core]()
                while case let node = IOIteratorNext(iterator), node != 0 {
                    defer { IOObjectRelease(node) }
                    guard let core = property(node,"logical-cpu-id") as? Int,
                          let group = property(node,"logical-cluster-id") as? Int,
                          let kind = (property(node,"cluster-type") as? Data)?.first,
                          (0..<64).contains(core) else { continue }
                    let raw=property(node,"die-id")
                    let die=(raw as? Int) ?? (raw as? Data).flatMap { data in
                        data.count==4 ? Int(data.withUnsafeBytes { $0.loadUnaligned(as:UInt32.self) }) : nil
                    } ?? 0
                    cores.append(Core(id:core,die:die,group:group,kind:kind))
                }
                var name = [CChar](repeating:0,count:64), length=name.count
                let hasSuper = sysctlbyname("hw.perflevel0.name",&name,&length,nil,0)==0 &&
                    name.withUnsafeBufferPointer { String(cString:$0.baseAddress!) }=="Super"
                result.cpu=clusters(cores,count:ProcessInfo.processInfo.processorCount,hasSuper:hasSuper)
            }
        }
        if card != 0, let n=property(card,"gpu-core-count") as? Int,n>0 {
            result.gpuCores=n
            if let config=property(card,"GPUConfigurationVariable") as? [String:Any],
               let groups=config["num_mgpus"] as? Int,
               let slots=config["num_cores"] as? Int,
               let masks=config["core_mask_list"] as? [Int],
               validMasks(masks, groups:groups, slots:slots, active:n) {
                result.gpu=masks
                result.slots=slots/groups
            }
        }
        return result
    }

    static func validMasks(_ masks: [Int], groups: Int, slots: Int, active: Int) -> Bool {
        groups>0 && groups==masks.count && slots>0 && slots%groups==0 &&
        (1...20).contains(slots/groups) && masks.allSatisfy { $0>0 && $0 < (1 << (slots/groups)) } &&
        masks.reduce(0,{ $0+$1.nonzeroBitCount })==active
    }
}

struct Probe {
    let key: UInt32
    let value: Float
    var cpu: Bool {
        let prefix=key >> 16, bank=(key >> 8) & 255
        return prefix==0x5470 || prefix==0x5465 || (prefix==0x5466 && (bank==48 || bank==52))
    }
    var name: String {
        withUnsafeBytes(of:key.bigEndian) { String(decoding:$0,as:UTF8.self) }
    }
}
