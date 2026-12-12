import Darwin
import Foundation
import Testing

@testable import WinBridgeCore

@Suite(.enabled(if: ProcessInfo.processInfo.environment["WINBRIDGE_TEST_TRANSFERS"] == "1"))
struct RecoveryTests {
  @Test func disconnectedControlSocketDoesNotPreventRestart() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let paths = Paths(home: root, name: "test")
    let bridge = Bridge(home: root)
    try fm.createDirectory(
      at: paths.dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(
      at: paths.run, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: paths.run) }
    var vm = Machine(name: "test")
    try bridge.save(vm, to: paths)
    vm.cpus += 1
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(server >= 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = paths.qmp.path.utf8CString
    try #require(bytes.count <= MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { dest in
      bytes.withUnsafeBytes { dest.copyBytes(from: $0) }
    }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && listen(server, 1) == 0)
    // The listener exists but won't send a greeting. Never treat it as stale.
    expectBridgeError("in_use") { try bridge.update(vm) }
    #expect(fm.fileExists(atPath: paths.qmp.path))
    close(server)
    try Data().write(to: paths.tpm)
    expectBridgeError("in_use") { try bridge.update(vm) }
    try fm.removeItem(at: paths.tpm)
    #expect(try bridge.status("test") == "stopped")
    try bridge.update(vm)
    #expect(try bridge.load("test").cpus == vm.cpus)
    #expect(!fm.fileExists(atPath: paths.qmp.path))
  }
}
