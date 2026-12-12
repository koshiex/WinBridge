import Darwin
import Foundation

public typealias JSONObject = [String: Any]

private func posix(_ message: String, code: Int32 = errno) -> BridgeError {
  BridgeError(
    code == ECONNREFUSED ? "connection_refused" : "socket_error",
    "\(message): \(String(cString:strerror(code)))")
}

final class JSONSocket {
  private let fd: Int32
  private var input = Data()
  private static let maxResponse = 64 << 20
  private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  init(descriptor: Int32) throws {
    fd = descriptor
    var enabled: Int32 = 1
    guard
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
      fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    else {
      throw posix("Configure socket")
    }
  }

  convenience init(_ path: URL, deadline: TimeInterval = .infinity) throws {
    let bytes = path.path.utf8CString
    var address = sockaddr_un()
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw BridgeError("socket_path", "Unix socket path is too long.")
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw posix("Open socket") }
    try self.init(descriptor: fd)
    address.sun_family = sa_family_t(AF_UNIX)
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    address.sun_len = UInt8(size)
    withUnsafeMutableBytes(of: &address.sun_path) { out in
      bytes.withUnsafeBytes { out.copyBytes(from: $0) }
    }
    let result = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
    }
    if result != 0 {
      guard errno == EINPROGRESS else { throw posix("Connect to \(path.lastPathComponent)") }
      try wait(POLLOUT, until: min(deadline, now + 2))
      var error: Int32 = 0
      var count = socklen_t(MemoryLayout<Int32>.size)
      guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &count) == 0 else {
        throw posix("Connect")
      }
      if error != 0 { throw posix("Connect", code: error) }
    }
  }

  deinit { close(fd) }

  func peerPID() throws -> pid_t {
    var pid: pid_t = 0
    var length = socklen_t(MemoryLayout.size(ofValue: pid))
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else {
      throw BridgeError("peer_pid", "Не удалось определить процесс окна Windows.")
    }
    return pid
  }

  private func wait(_ event: Int32, until deadline: TimeInterval) throws {
    var pending = pollfd(fd: fd, events: Int16(event), revents: 0)
    while now < deadline {
      let ms = Int32(min(Double(Int32.max), max(1, ceil((deadline - now) * 1000))))
      let n = poll(&pending, 1, ms)
      if n > 0 { return }
      if n < 0 && errno != EINTR { throw posix("Wait") }
    }
    throw BridgeError(
      "timeout", "No response before the deadline. Check the VM and the guest session.")
  }

  func write(_ frame: JSONObject, timeout: TimeInterval) throws {
    var data = try JSONSerialization.data(withJSONObject: frame, options: [.withoutEscapingSlashes])
    guard data.count <= 4 << 20 else {
      throw BridgeError("large_request", "Request exceeds 4 MiB.")
    }
    data.append(10)
    let deadline = now + timeout
    try data.withUnsafeBytes { bytes in
      var done = 0
      while done < bytes.count {
        try wait(POLLOUT, until: deadline)
        let count = Darwin.send(fd, bytes.baseAddress!.advanced(by: done), bytes.count - done, 0)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
        guard count > 0 else { throw posix("Write") }
        done += count
      }
    }
  }

  func read(timeout: TimeInterval) throws -> JSONObject {
    let deadline = now + timeout
    var chunk = [UInt8](repeating: 0, count: 65536)
    var start = input.startIndex
    while true {
      if let end = input[start...].firstIndex(of: 10) {
        let line = input[..<end]
        input.removeSubrange(...end)
        guard line.count <= Self.maxResponse,
          let frame = try? JSONSerialization.jsonObject(with: line) as? JSONObject
        else {
          throw BridgeError("invalid_reply", "Expected a JSON object within the response limit.")
        }
        return frame
      }
      guard input.count <= Self.maxResponse else {
        throw BridgeError("large_response", "Response exceeds 64 MiB.")
      }
      try wait(POLLIN, until: deadline)
      let count = Darwin.recv(fd, &chunk, chunk.count, 0)
      if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
      if count < 0 { throw posix("Read") }
      guard count > 0 else {
        throw BridgeError("disconnected", "Connection closed before a full response.")
      }
      // Data can rebase indices on append, so retain a byte count rather than an index.
      let existing = input.count
      input.append(contentsOf: chunk.prefix(count))
      start = input.startIndex + existing
    }
  }

  func reply(id: String, timeout: TimeInterval) throws -> JSONObject {
    let deadline = now + timeout
    while now < deadline {
      let next = try read(timeout: deadline - now)
      if next["id"] as? String == id { return next }
    }
    throw BridgeError("timeout", "No reply matched this request.")
  }
}

final class Monitor {
  let socket: JSONSocket
  init(_ path: URL) throws {
    socket = try JSONSocket(path)
    guard try socket.read(timeout: 2)["QMP"] != nil else {
      throw BridgeError("qmp_greeting", "Expected QMP greeting.")
    }
    try execute("qmp_capabilities")
  }

  @discardableResult
  func execute(_ op: String, _ args: JSONObject = [:], timeout: TimeInterval = 5) throws
    -> JSONObject
  {
    let id = UUID().uuidString
    try socket.write(["execute": op, "arguments": args, "id": id], timeout: timeout)
    let reply = try socket.reply(id: id, timeout: timeout)
    if let failure = reply["error"] as? JSONObject {
      throw BridgeError("qmp", failure["desc"] as? String ?? "QMP rejected \(op).")
    }
    guard let value = reply["return"] as? JSONObject else {
      throw BridgeError("invalid_reply", "Missing QMP result for \(op).")
    }
    return value
  }
}
