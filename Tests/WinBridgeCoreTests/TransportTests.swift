import Darwin
import Foundation
import Testing

@testable import WinBridgeCore

struct TransportTests {
  private func pair() throws -> (JSONSocket, FileHandle) {
    var fds = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw POSIXError(.EIO) }
    let peer = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    return (try JSONSocket(descriptor: fds[0]), peer)
  }

  @Test func activateOnlyNamedCocoaGuest() throws {
    let match: JSONObject = ["name": "office"]
    let cocoa: JSONObject = ["type": "cocoa"]
    try Monitor.validateWindow("office", identity: match, display: cocoa)
    expectBridgeError("wrong_machine") {
      try Monitor.validateWindow("office", identity: ["name": "other"], display: cocoa)
    }
    expectBridgeError("no_window") {
      try Monitor.validateWindow("office", identity: match, display: ["type": "none"])
    }
  }

  @Test func multipleFramesAndUTF8() throws {
    let (socket, writer) = try pair()
    try writer.write(contentsOf: Data("{\"word\":\"тест\"}\r\n{\"count\":3}\n".utf8))
    #expect(try socket.read(timeout: 1)["word"] as? String == "тест")
    #expect(try socket.read(timeout: 1)["count"] as? Int == 3)
  }

  @Test func timeoutWhenPeerIsSilent() throws {
    let (socket, writer) = try pair()
    withExtendedLifetime(writer) {
      expectBridgeError("timeout") { try socket.read(timeout: 0.05) }
    }
  }

  @Test func rejectMalformedOrPartialInput() throws {
    for s in ["[]\n", "123\n", "garbage\n", "{\"a\":1}"] {
      let (socket, writer) = try pair()
      try writer.write(contentsOf: Data(s.utf8))
      try writer.close()
      expectBridgeError(s.hasSuffix("\n") ? "invalid_reply" : "disconnected") {
        try socket.read(timeout: 0.2)
      }
    }
  }

  @Test func disconnectedPeerDoesNotTriggerSIGPIPE() throws {
    let (socket, writer) = try pair()
    try writer.close()
    expectBridgeError("socket_error") { try socket.write(["a": 1], timeout: 1) }
  }

  @Test func commandIgnoresUnrelatedEvents() throws {
    let (socket, writer) = try pair()
    let frames =
      "{\"event\":\"RESET\"}\r\n{\"return\":{},\"id\":\"old\"}\r\n{\"id\":\"new\",\"return\":{\"status\":\"running\"}}\r\n"
    try writer.write(contentsOf: Data(frames.utf8))
    let answer = try socket.reply(id: "new", timeout: 1)
    #expect((answer["return"] as? JSONObject)?["status"] as? String == "running")
  }

  @Test func secureRuntimeDirectoryRejectsSymlink() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createSymbolicLink(
      at: dir, withDestinationURL: FileManager.default.temporaryDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    expectBridgeError("unsafe_directory") { try ensurePrivate(dir) }
  }

  @Test func partialMultibyteFrameSurvivesTimeout() throws {
    let (socket, writer) = try pair()
    let prefix = Data("{\"old\":true}\n{\"word\":\"".utf8)
    let letter = Data("я".utf8)
    try writer.write(contentsOf: prefix + letter.prefix(1))
    #expect(try socket.read(timeout: 1)["old"] as? Bool == true)
    expectBridgeError("timeout") { try socket.read(timeout: 0.02) }
    try writer.write(contentsOf: letter.dropFirst() + Data("\"}\r\n{}\n".utf8))
    #expect(try socket.read(timeout: 1)["word"] as? String == "я")
    #expect(try socket.read(timeout: 1).isEmpty)
  }

  @Test func invalidFrameDoesNotConsumeNextReply() throws {
    let (socket, writer) = try pair()
    try writer.write(contentsOf: Data([255, 10]) + Data("{\"ok\":true}\n".utf8))
    expectBridgeError("invalid_reply") { try socket.read(timeout: 1) }
    #expect(try socket.read(timeout: 1)["ok"] as? Bool == true)
  }

  @Test func oversizedRequestNeverReachesPeer() throws {
    let (socket, peer) = try pair()
    let reader = try JSONSocket(descriptor: dup(peer.fileDescriptor))
    let huge = String(repeating: "x", count: 4 << 20)
    expectBridgeError("large_request") { try socket.write(["data": huge], timeout: 1) }
    let value = "строка\n/путь/в файл/"
    try socket.write(["data": value], timeout: 1)
    #expect(try reader.read(timeout: 1)["data"] as? String == value)
  }

  @Test func socketPathLengthUsesUTF8Bytes() {
    let path = URL(fileURLWithPath: "/" + String(repeating: "ж", count: 52))
    expectBridgeError("socket_path") { try JSONSocket(path) }
  }
}
