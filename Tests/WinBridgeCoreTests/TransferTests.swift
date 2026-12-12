import Darwin
import Foundation
import Testing

@testable import WinBridgeCore

/// The peer is scoped to a single, private test directory. It never starts a VM.
private final class FilePeer {
  private let queue = DispatchQueue(label: "WinBridge.TransferTests")
  private var requests: Result<[JSONObject], Error>?

  func start(
    listener: Int32, replies: [JSONObject], ok: Any,
    onRequest: @escaping (JSONObject) throws -> Void
  ) {
    queue.async {
      self.requests = Result {
        var pending = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&pending, 1, 5000) == 1 else { throw POSIXError(.ETIMEDOUT) }
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { throw POSIXError(.EIO) }
        let socket = try JSONSocket(descriptor: connection)
        return try replies.map { reply in
          let request = try socket.read(timeout: 5)
          guard let id = request["id"] as? String else { throw POSIXError(.EPROTO) }
          try onRequest(request)
          if let code = reply["error"] as? String {
            try socket.write(["id": id, "ok": false, "error": ["code": code]], timeout: 5)
          } else {
            try socket.write(["id": id, "ok": ok, "result": reply], timeout: 5)
          }
          return request
        }
      }
    }
  }

  func finish() throws -> [JSONObject] {
    try queue.sync { try #require(requests).get() }
  }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["WINBRIDGE_TEST_TRANSFERS"] == "1"))
struct TransferTests {
  private let remote = #"C:\Temp\Пример.bin"#

  private let uploadID = "00112233445566778899aabbccddeeff"
  private var begin: JSONObject { ["uploadId": uploadID] }
  private let abort: JSONObject = ["aborted": true]

  @discardableResult
  private func exchange(
    replies: [JSONObject], ok: Any = true, onRequest: ((JSONObject, URL) throws -> Void)? = nil,
    _ client: (Bridge, URL) throws -> Void
  ) throws -> [JSONObject] {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let paths = Paths(home: root, name: "test")
    let service = Bridge(home: root)
    try fm.createDirectory(
      at: paths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(
      at: paths.run, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: paths.run) }
    try service.save(Machine(name: "test"), to: paths)

    let sample = root.appendingPathComponent("sample.bin")
    // No listener for tests that must reject the input before contacting Windows.
    if replies.isEmpty {
      try client(service, sample)
      return []
    }
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw POSIXError(.EIO) }
    defer { close(listener) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = paths.guest.path.utf8CString
    try #require(bytes.count <= MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { target in
      bytes.withUnsafeBytes { target.copyBytes(from: $0) }
    }
    let bound = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, listen(listener, 1) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let peer = FilePeer()
    peer.start(listener: listener, replies: replies, ok: ok) { try onRequest?($0, sample) }
    let result = Result { try client(service, sample) }
    let requests = try peer.finish()
    try result.get()
    let leftovers = try fm.contentsOfDirectory(atPath: root.path)
    #expect(!leftovers.contains(where: { $0.hasPrefix(".winbridge-") }))
    return requests
  }

  @Test func uploadPreservesChunkBoundariesAndBinaryContent() throws {
    let limit = 1 << 20
    let bytes = Data(repeating: 30, count: limit) + Data([0, 255])
    let requests = try exchange(replies: [
      begin, ["written": limit, "size": limit], ["written": 2, "size": limit + 2],
      ["size": bytes.count],
    ]) { bridge, local in
      try bytes.write(to: local)
      #expect(try bridge.put("test", local: local, remote: remote) == bytes.count)
    }
    #expect(
      requests.compactMap { $0["op"] as? String } == [
        "file.begin", "file.append", "file.append", "file.commit",
      ])
    let first = try #require(requests.first?["args"] as? JSONObject)
    #expect(first["path"] as? String == remote)
    #expect(first["size"] as? Int == bytes.count)
    var collected = Data()
    for request in requests.dropFirst() {
      let args = try #require(request["args"] as? JSONObject)
      #expect(args["uploadId"] as? String == uploadID)
      #expect(args["path"] == nil)
      if request["op"] as? String == "file.commit" { continue }
      #expect(args["offset"] as? Int == collected.count)
      let encoded = try #require(args["data"] as? String)
      collected.append(try #require(Data(base64Encoded: encoded)))
    }
    #expect(collected == bytes)
  }

  @Test func emptyUploadCommitsWithoutAppend() throws {
    let requests = try exchange(replies: [begin, ["size": 0]]) { bridge, local in
      try Data().write(to: local)
      #expect(try bridge.put("test", local: local, remote: remote) == 0)
    }
    #expect(requests.compactMap { $0["op"] as? String } == ["file.begin", "file.commit"])
    let args = try #require(requests.first?["args"] as? JSONObject)
    #expect(args["size"] as? Int == 0)
  }

  @Test func uploadRequiresCompleteAcknowledgement() throws {
    for reply in [["written": 1, "size": 2], ["written": 2, "size": 1]] {
      let requests = try exchange(replies: [begin, reply, abort]) { bridge, local in
        try Data([1, 2]).write(to: local)
        expectBridgeError("short_write") { try bridge.put("test", local: local, remote: remote) }
      }
      #expect(requests.last?["op"] as? String == "file.abort")
    }
  }

  @Test func failedSecondChunkAbortsWithoutPublishingOrRetrying() throws {
    let limit = 1 << 20
    for cleanup in [abort, ["error": "cleanup_failed"]] {
      let requests = try exchange(replies: [
        begin, ["written": limit, "size": limit], ["error": "disk_full"], cleanup,
      ]) { bridge, local in
        try Data(repeating: 9, count: limit + 1).write(to: local)
        expectBridgeError("disk_full") { try bridge.put("test", local: local, remote: remote) }
      }
      #expect(
        requests.compactMap { $0["op"] as? String } == [
          "file.begin", "file.append", "file.append", "file.abort",
        ])
      let args = try #require(requests.last?["args"] as? JSONObject)
      #expect(args["uploadId"] as? String == uploadID)
    }
  }

  @Test func unsupportedAgentCannotFallBackToDestructiveWrite() throws {
    let requests = try exchange(replies: [["error": "unknown_operation"]]) { bridge, local in
      try Data([1]).write(to: local)
      expectBridgeError("guest_update_required") {
        try bridge.put("test", local: local, remote: remote)
      }
    }
    #expect(requests.compactMap { $0["op"] as? String } == ["file.begin"])
  }

  @Test func rejectsNonRegularInputBeforeConnecting() throws {
    try exchange(replies: []) { bridge, local in
      try #require(mkfifo(local.path, 0o600) == 0)
      for source in [local, local.deletingLastPathComponent(), URL(fileURLWithPath: "/dev/zero")] {
        expectBridgeError("invalid_source") {
          try bridge.put("test", local: source, remote: remote)
        }
      }
    }
  }

  @Test func changedSourceIsNeverCommitted() throws {
    let append: JSONObject = ["written": 1, "size": 1]
    for trigger in ["file.begin", "file.append"] {
      let requests = try exchange(
        replies: trigger == "file.begin" ? [begin, abort] : [begin, append, abort],
        onRequest: { request, local in
          guard request["op"] as? String == trigger else { return }
          let writer = try FileHandle(forWritingTo: local)
          defer { try? writer.close() }
          try writer.truncate(atOffset: trigger == "file.begin" ? 0 : 2)
        },
        { bridge, local in
          try Data([1]).write(to: local)
          expectBridgeError("source_changed") {
            try bridge.put("test", local: local, remote: remote)
          }
        })
      #expect(requests.last?["op"] as? String == "file.abort")
    }
  }

  @Test func rejectsInvalidUploadIdentifiers() throws {
    for id in [uploadID.uppercased(), uploadID + "0", String(repeating: "z", count: 32)] {
      try exchange(replies: [["uploadId": id]]) { bridge, local in
        try Data([1]).write(to: local)
        expectBridgeError("invalid_reply") { try bridge.put("test", local: local, remote: remote) }
      }
    }
  }

  @Test func invalidCommitSizeIsNotReportedAsSuccess() throws {
    let invalid: [JSONObject] = [["size": true], ["size": 0], [:]]
    for reply in invalid {
      let requests = try exchange(replies: [begin, ["written": 1, "size": 1], reply, abort]) {
        bridge, local in
        try Data([1]).write(to: local)
        expectBridgeError("invalid_reply") { try bridge.put("test", local: local, remote: remote) }
      }
      #expect(requests.last?["op"] as? String == "file.abort")
    }
  }

  @Test func downloadHonorsByteOffsetsAndPrivatePermissions() throws {
    let requests = try exchange(replies: [
      ["data": "AP8=", "eof": false], ["data": "AQ==", "eof": true],
    ]) { bridge, local in
      #expect(try bridge.get("test", remote: remote, local: local) == 3)
      #expect(try Data(contentsOf: local) == Data([0, 255, 1]))
      let attributes = try FileManager.default.attributesOfItem(atPath: local.path)
      #expect(attributes[.posixPermissions] as? Int == 0o600)
    }
    for (request, offset) in zip(requests, [0, 2]) {
      #expect(request["op"] as? String == "file.read")
      let args = try #require(request["args"] as? JSONObject)
      #expect(args["path"] as? String == remote)
      #expect(args["offset"] as? Int == offset)
      #expect(args["count"] as? Int == 1 << 20)
    }
  }

  @Test func invalidDownloadNeverPublishesIncompleteData() throws {
    let invalid: [JSONObject] = [
      ["data": "", "eof": false], ["data": "!!!", "eof": true],
      ["data": Data(repeating: 0, count: (1 << 20) + 1).base64EncodedString(), "eof": true],
    ]
    for reply in invalid {
      try exchange(replies: [["data": "AQ==", "eof": false], reply]) { bridge, local in
        expectBridgeError("invalid_chunk") { try bridge.get("test", remote: remote, local: local) }
        #expect(!FileManager.default.fileExists(atPath: local.path))
      }
    }
  }

  @Test func existingDownloadDestinationIsPreserved() throws {
    try exchange(replies: [["data": "AP8=", "eof": true]]) { bridge, local in
      let original = Data("existing".utf8)
      try original.write(to: local)
      #expect(throws: CocoaError.self) { try bridge.get("test", remote: remote, local: local) }
      #expect(try Data(contentsOf: local) == original)
    }
  }

  @Test func rejectNumericSuccessFlag() throws {
    try exchange(replies: [[:]], ok: 1) { bridge, _ in
      expectBridgeError("invalid_reply") { try bridge.rpc("test", operation: "ping") }
    }
  }

  @Test func rejectNumericEndOfFileFlag() throws {
    try exchange(replies: [["data": "AQ==", "eof": 1]]) { bridge, local in
      expectBridgeError("invalid_chunk") { try bridge.get("test", remote: remote, local: local) }
      #expect(!FileManager.default.fileExists(atPath: local.path))
    }
  }

  @Test func rejectBooleanWriteAcknowledgement() throws {
    let invalid: [JSONObject] = [["written": true, "size": 1], ["written": 1, "size": true]]
    for reply in invalid {
      try exchange(replies: [begin, reply, abort]) { bridge, local in
        try Data([1]).write(to: local)
        expectBridgeError("short_write") { try bridge.put("test", local: local, remote: remote) }
      }
    }
  }
}
