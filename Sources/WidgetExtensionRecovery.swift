// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
import Darwin
import Foundation

/// An in-place update can leave WidgetKit serving the previous executable.
/// Bundle.main reads the new Info.plist even in the old process. Compare the
/// mapped executable with the installed file instead, once on upgrade or repair.
enum WidgetExtensionRecovery {
    private static let executable = "OruviWidgets"
    static let relativePath = "Contents/PlugIns/OruviWidgets.appex/Contents/MacOS/OruviWidgets"

    struct Image: Equatable {
        let path: String
        let device: dev_t
        let inode: UInt64

        func isSuperseded(by installed: Image, staging: String) -> Bool {
            guard device == installed.device, inode != 0, installed.inode != 0,
                  inode != installed.inode else { return false }
            if path == installed.path { return true }
            return path.hasPrefix(staging + "/") && path.hasSuffix("/Oruvi.app/" + relativePath)
                && !path.split(separator: "/").contains("..")
        }
    }

    private static func mappedImage(of pid: pid_t) -> Image? {
        var name = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == executable else { return nil }
        var info = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.prp_vip.vip_path) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        let file = info.prp_vip.vip_vi.vi_stat
        return Image(path: path, device: dev_t(bitPattern: file.vst_dev), inode: file.vst_ino)
    }

    static func superseded(in app: URL) -> [(pid_t, Image)] {
        let installedURL = app.appendingPathComponent(relativePath).resolvingSymlinksInPath()
        var file = stat()
        guard stat(installedURL.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return [] }
        let installed = Image(path: installedURL.path, device: file.st_dev, inode: file.st_ino)
        let staging = URL.cachesDirectory.appendingPathComponent("com.kaizentrick.Oruvi/org.sparkle-project.Sparkle/Installation").path
        let type = UInt32(PROC_UID_ONLY)
        let bytes = proc_listpids(type, getuid(), nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<pid_t>.stride
        var ids = [pid_t](repeating: 0, count: Int(bytes) / stride + 16)
        let read = ids.withUnsafeMutableBytes { proc_listpids(type, getuid(), $0.baseAddress, Int32($0.count)) }
        guard read > 0 else { return [] }
        return ids.prefix(Int(read) / stride).compactMap { pid in
            guard pid > 1, let image = mappedImage(of: pid),
                  image.isSuperseded(by: installed, staging: staging) else { return nil }
            return (pid, image)
        }
    }

    static func retireSupersededExtension() {
        guard Bundle.main.bundleIdentifier == "com.kaizentrick.Oruvi" else { return }
        for (pid, image) in superseded(in: Bundle.main.bundleURL) {
            // Recheck the mapping immediately before requesting a graceful exit.
            // Never signal the current extension, another app, or a system daemon.
            if mappedImage(of: pid) == image { kill(pid, SIGTERM) }
        }
    }
}
