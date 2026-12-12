import Foundation
import Testing

@testable import WinBridgeCore

struct PrivateFileTests {
  private let fm = FileManager.default
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)

  @Test func partialOutputIsNeverPublished() throws {
    try ensurePrivate(root)
    defer { try? fm.removeItem(at: root) }
    let destination = root.appendingPathComponent("frame.png")
    expectBridgeError("interrupted") {
      try writeNewFile(at: destination) { file -> Void in
        try file.write(contentsOf: Data([1, 2]))
        #expect(!fm.fileExists(atPath: destination.path))
        throw BridgeError("interrupted", "Stopped before the last bytes.")
      }
    }
    #expect(try fm.contentsOfDirectory(atPath: root.path).isEmpty)
  }

  @Test func destinationCreatedDuringWriteIsPreserved() throws {
    try ensurePrivate(root)
    defer { try? fm.removeItem(at: root) }
    let destination = root.appendingPathComponent("frame.png")
    let first = Data([1, 2, 3])
    #expect(throws: CocoaError.self) {
      try writeNewFile(at: destination) { file in
        try file.write(contentsOf: Data([4, 5, 6]))
        try first.write(to: destination, options: .withoutOverwriting)
      }
    }
    #expect(try Data(contentsOf: destination) == first)
    #expect(try fm.contentsOfDirectory(atPath: root.path) == ["frame.png"])
  }

  @Test func destinationSymlinkIsNotFollowedOrReplaced() throws {
    try ensurePrivate(root)
    defer { try? fm.removeItem(at: root) }
    let target = root.appendingPathComponent("absent")
    let destination = root.appendingPathComponent("frame.png")
    try fm.createSymbolicLink(at: destination, withDestinationURL: target)
    #expect(throws: CocoaError.self) {
      try writeNewFile(at: destination) { try $0.write(contentsOf: Data([1])) }
    }
    #expect(try fm.destinationOfSymbolicLink(atPath: destination.path) == target.path)
    #expect(!fm.fileExists(atPath: target.path))
  }
}
