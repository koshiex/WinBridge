import Foundation
import Testing

@testable import WinBridgeCore

struct StorageTests {
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)

  @Test func missingISODoesNotLeaveMachine() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let service = Bridge(home: root)
    var vm = Machine(name: "test")
    vm.installer = root.appendingPathComponent("nonexistent.iso").path
    expectBridgeError("missing_iso") { try service.create(vm) }
    #expect(try service.list().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: root.path))
  }

  @Test func lockIsExclusiveAndReleasedAfterError() throws {
    try ensurePrivate(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("instance.lock")
    expectBridgeError("expected") {
      try locked(path) {
        expectBridgeError("busy") { try locked(path) {} }
        throw BridgeError("expected", "Failure inside lock")
      }
    }
    try locked(path) {}
  }

  @Test func machineWithWrongNameCannotRedirectAction() throws {
    let service = Bridge(home: root)
    let paths = Paths(home: root, name: "test")
    try FileManager.default.createDirectory(
      at: paths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    try JSONEncoder().encode(Machine(name: "other")).write(to: paths.config)
    expectBridgeError("invalid_config") { try service.load("test") }
  }

  @Test func locksNeverFollowSymlinks() throws {
    try ensurePrivate(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("missing")
    let lock = root.appendingPathComponent("instance.lock")
    try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: destination)
    expectBridgeError("lock_failed") { try locked(lock) {} }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
  }

  @Test func privateDirectoryRejectsGroupAccess() throws {
    try ensurePrivate(root)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: root.path)
    expectBridgeError("unsafe_directory") { try ensurePrivate(root) }
  }

  @Test func loadValidatesEditedConfigAndListSortsMachines() throws {
    try ensurePrivate(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = Bridge(home: root)
    for name in ["Zulu", "Alpha"] {
      let paths = Paths(home: root, name: name)
      try FileManager.default.createDirectory(
        at: paths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try service.save(Machine(name: name), to: paths)
    }
    #expect(try service.list().map(\.name) == ["Alpha", "Zulu"])
    let alpha = Paths(home: root, name: "Alpha")
    var invalid = Machine(name: "Alpha")
    invalid.diskGiB = 0
    try JSONEncoder().encode(invalid).write(to: alpha.config)
    expectBridgeError("invalid_resources") { try service.load("Alpha") }
    let backup = Paths(home: root, name: "Backup")
    try FileManager.default.copyItem(at: Paths(home: root, name: "Zulu").dir, to: backup.dir)
    #expect(try service.list().map(\.name) == ["Zulu"])
    #expect(try service.inventory().unavailable == ["Alpha", "Backup"])
  }

  @Test func failedUpdatesPreserveConfigAndReleaseControlLock() throws {
    let paths = Paths(home: root, name: "test")
    let service = Bridge(home: root)
    let fm = FileManager.default
    try fm.createDirectory(
      at: paths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    // A random storage root gives us a unique runtime path. Only remove it if we created it.
    try fm.createDirectory(
      at: paths.run, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: paths.run) }
    let original = Machine(name: "test")
    try service.save(original, to: paths)
    let config = try Data(contentsOf: paths.config)
    #expect(try service.status("test") == "stopped")
    var replacement = original
    replacement.diskGiB += 1
    expectBridgeError("size_fixed") { try service.update(replacement) }
    replacement = original
    replacement.network = false
    try Data().write(to: paths.qmp)
    expectBridgeError("in_use") { try service.update(replacement) }
    #expect(try Data(contentsOf: paths.config) == config)
    try fm.removeItem(at: paths.qmp)
    try service.update(replacement)
    #expect(try service.load("test").network == false)
  }
}
