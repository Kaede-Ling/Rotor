import Foundation
import Security
import CryptoKit
import MachO

enum FanComponent {
    case missing, outdated, inactive, ready

    static func detect(in library:URL, hash:Data?, available:Bool)->Self {
        let tool=library.appendingPathComponent("PrivilegedHelperTools/"+FanInstaller.label)
        let job=library.appendingPathComponent("LaunchDaemons/"+FanInstaller.label+".plist")
        guard FileManager.default.fileExists(atPath:job.path),
              FileManager.default.isExecutableFile(atPath:tool.path) else { return .missing }
        guard let hash, hash.count==20,
              (try? Data(contentsOf:tool.appendingPathExtension("cdhash")))==hash else { return .outdated }
        return available ? .ready:.inactive
    }

    static var current:Self {
        detect(in:URL(fileURLWithPath:"/Library"),hash:FanInstaller.runningHash,available:rotorServiceAvailable())
    }

    var action:String? {
        switch self {
        case .missing: return "启用调速"
        case .outdated: return "更新组件"
        default: return nil
        }
    }
    var hint:String? {
        switch self {
        case .missing: return "首次启用需要管理员授权"
        case .outdated: return "更新调速组件需要管理员授权"
        case .inactive: return "调速组件未启动，请在系统设置中检查后台项目"
        case .ready: return nil
        }
    }
}

enum FanInstaller {
    static let label="local.kaede.Rotor.Fan"
    private static let flags=SecCSFlags(rawValue:0)
    enum Failure:Error { case invalidApp, package }

    private static func digest(_ code:SecStaticCode)->Data? {
        var info:CFDictionary?
        guard SecCodeCopySigningInformation(code,flags,&info)==errSecSuccess else { return nil }
        return (info as? [String:Any])?[kSecCodeInfoUnique as String] as? Data
    }

    // Locating a static binary from a running process is only a hint.
    // Confirm that the kernel's running guest satisfies that exact CDHash.
    static func verifiedHash()->Data? {
        var process:SecCode?
        var code:SecStaticCode?
        guard SecCodeCopySelf(flags,&process)==errSecSuccess,let process,
              SecCodeCopyStaticCode(process,flags,&code)==errSecSuccess,let code else { return nil }
        guard let hash=digest(code),hash.count==20 else { return nil }
        let hex=hash.map { String(format:"%02x",$0) }.joined()
        let rule="identifier \"local.kaede.Rotor\" and cdhash H\"\(hex)\""
        var requirement:SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString,flags,&requirement)==errSecSuccess,
              let requirement,SecCodeCheckValidity(process,flags,requirement)==errSecSuccess else { return nil }
        return hash
    }

    static let runningHash=verifiedHash()

    // The expected package hash comes from the running executable's signed
    // read-only segment. An on-disk resource is never its own trust anchor.
    static func packageDigest()->Data? {
        let header=(#dsohandle).assumingMemoryBound(to:mach_header_64.self)
        var size:UInt=0
        guard let bytes=getsectiondata(header,"__TEXT","__RotorInputs",&size),size==32 else { return nil }
        return Data(bytes:bytes,count:Int(size))
    }

    // Only fixed-length hex values enter this program. The package path is
    // passed as a quoted positional argument, never as source code.
    static func installationScript(digest:Data,client:Data,length:Int) throws ->String {
        guard digest.count==32,client.count==20,length>0 else { throw Failure.invalidApp }
        let expected=digest.map { String(format:"%02x",$0) }.joined()
        let pin=client.map { String(format:"%02x",$0) }.joined()
        let program="""
        umask 077
        work=$(/usr/bin/mktemp -d /private/var/root/Rotor.XXXXXXXX)
        trap '/bin/rm -rf "$work"' EXIT
        /usr/bin/head -c \(length) < "$1" > "$work/RotorFan.pkg"
        actual=$(/usr/bin/shasum -a 256 < "$work/RotorFan.pkg")
        test "${actual%% *}" = "\(expected)"
        /usr/bin/printf '%s' '\(pin)' | /usr/bin/xxd -r -p > "$work/client"
        test "$(/usr/bin/wc -c < "$work/client")" -eq 20
        /bin/chmod 0644 "$work/client"
        /usr/sbin/installer -pkg "$work/RotorFan.pkg" -target /
        /bin/mv -fh "$work/client" /Library/PrivilegedHelperTools/\(label).cdhash
        """
        // Serialize setup across app copies until Installer and the pin update both finish.
        let escaped=program.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
        return """
        on run argv
            set programText to "\(escaped)"
            set commandText to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/private/var/root /usr/bin/lockf -t 0 /private/var/root/local.kaede.Rotor.Fan.lock /bin/sh -eu -c " & quoted form of programText & " Rotor " & quoted form of (item 1 of argv)
            try
                do shell script commandText with administrator privileges
            on error number -128
                return "cancelled"
            end try
            return "installed"
        end run
        """
    }

    static func open() async throws {
        try await Task.detached(priority:.userInitiated) {
            guard let hash=verifiedHash(),hash==runningHash,let digest=packageDigest(),
                  let file=Bundle.main.url(forResource:"RotorFan",withExtension:"pkg"),
                  let data=try? Data(contentsOf:file),Data(SHA256.hash(data:data))==digest else {
                throw Failure.invalidApp
            }
            // macOS collects credentials. Installer only sees the protected
            // copy after a second digest check inside the authorized action.
            let script=try installationScript(digest:digest,client:hash,length:data.count)
            let process=Process(),result=Pipe()
            process.executableURL=URL(fileURLWithPath:"/usr/bin/osascript")
            process.arguments=["-e",script,file.path]
            process.standardOutput=result
            try process.run()
            let output=result.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let status=String(decoding:output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            if status=="cancelled" { throw CancellationError() }
            guard process.terminationStatus==0,status=="installed" else { throw Failure.package }
        }.value
    }
}
