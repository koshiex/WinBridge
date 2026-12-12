import CoreFoundation
import Foundation

// JSONSerialization bridges 0 and 1 to Bool as well as Int through NSNumber.
// A number must never be mistaken for end-of-file, or a Boolean for a byte count.
private func flag(_ value: Any?) -> Bool? {
  guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
    return nil
  }
  return number.boolValue
}

private func integer(_ value: Any?) -> Int? {
  guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
    return nil
  }
  return number as? Int
}

final class Guest {
  let channel: JSONSocket
  private let deadline: TimeInterval
  private var remaining: TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }

  init(_ path: URL, deadline: TimeInterval = .infinity) throws {
    self.deadline = deadline
    channel = try JSONSocket(path, deadline: deadline)
  }

  func call(_ operation: String, _ args: JSONObject = [:]) throws -> JSONObject {
    let id = UUID().uuidString
    let ms = (args["timeoutMs"] as? Int) ?? (operation == "powershell" ? 30000 : 10000)
    let timeout = operation == "ping" ? 3.0 : min(600, max(0, Double(ms) / 1000)) + 10
    try channel.write(["op": operation, "id": id, "args": args], timeout: min(10, remaining))
    let response = try channel.reply(id: id, timeout: min(timeout, remaining))
    if let error = response["error"] as? JSONObject {
      throw BridgeError(
        error["code"] as? String ?? "guest_error",
        error["message"] as? String ?? "Guest command failed.")
    }
    guard flag(response["ok"]) == true, let result = response["result"] as? JSONObject else {
      throw BridgeError("invalid_reply", "Invalid WinBridge Guest response.")
    }
    return result
  }
}

extension Bridge {
  public func rpc(_ name: String, operation: String, args: JSONObject = [:]) throws -> JSONObject {
    try access(name, guest: true) { _, paths in
      try Guest(paths.guest).call(operation, args)
    }
  }

  public func wait(_ name: String, timeoutSeconds: Int = 180) throws -> JSONObject {
    guard timeoutSeconds > 0 else {
      throw BridgeError("usage", "Specify a positive number of seconds.")
    }
    let deadline = ProcessInfo.processInfo.systemUptime + Double(timeoutSeconds)
    var remaining: TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }
    while remaining > 0 {
      do {
        // Never hold the guest lock during the retry delay or replay user commands.
        let result = try access(name, guest: true) { _, paths in
          try Guest(paths.guest, deadline: deadline).call("ping")
        }
        guard let interactive = flag(result["interactive"]),
          let session = integer(result["session"])
        else { throw BridgeError("invalid_reply", "Missing or invalid guest session details.") }
        if interactive && session > 0 { return result }
      } catch let error as BridgeError
        where ["connection_refused", "busy", "disconnected", "socket_error", "timeout"].contains(
          error.code)
      {
        // The serial port or its current client may still be starting up.
      }
      if remaining > 0 { Thread.sleep(forTimeInterval: min(1, remaining)) }
    }
    throw BridgeError(
      "timeout", "No interactive guest session. Check the VM and sign in to Windows.")
  }

  // ACPI can wake a sleeping display without shutting down Windows. Use the
  // signed-in session when available. Never repeat a dispatched shutdown.
  func requestGuestShutdown(_ name: String) throws -> Bool {
    do {
      return try access(name, guest: true) { _, paths in
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        guard let guest = try? Guest(paths.guest, deadline: deadline),
          let info = try? guest.call("ping"), flag(info["interactive"]) == true,
          let session = integer(info["session"]), session > 0
        else { return false }
        let reply = try guest.call(
          "run", ["path": #"C:\Windows\System32\shutdown.exe"#, "arguments": ["/s", "/t", "0"]])
        guard let pid = integer(reply["pid"]), pid > 0 else {
          throw BridgeError("invalid_reply", "Windows did not confirm the shutdown request.")
        }
        return true
      }
    } catch let error as BridgeError where error.code == "busy" {
      return false
    }
  }

  public func put(_ name: String, local: URL, remote: String) throws -> Int {
    try access(name, guest: true) { _, paths in
      // A FIFO can block on open. Check the actual descriptor before contacting Windows.
      let fd = open(local.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
      guard fd >= 0 else { throw BridgeError("invalid_source", "Cannot open the local file.") }
      let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? handle.close() }
      var source = stat()
      guard fstat(fd, &source) == 0, source.st_mode & S_IFMT == S_IFREG,
        let size = Int(exactly: source.st_size), size >= 0
      else { throw BridgeError("invalid_source", "Expected a regular file on the Mac.") }

      let guest = try Guest(paths.guest)
      let begin: JSONObject
      do {
        begin = try guest.call("file.begin", ["path": remote, "size": size])
      } catch let error as BridgeError where error.code == "unknown_operation" {
        throw BridgeError(
          "guest_update_required", "Update WinBridge Guest in Windows before using put.")
      }
      guard let id = begin["uploadId"] as? String, id.utf8.count == 32,
        id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
      else { throw BridgeError("invalid_reply", "Invalid upload identifier.") }

      let changed = BridgeError("source_changed", "The local file changed during upload.")
      var committed = false
      defer {
        if !committed { _ = try? guest.call("file.abort", ["uploadId": id]) }
      }
      var offset = 0
      while offset < size {
        guard let data = try handle.read(upToCount: min(1 << 20, size - offset)), !data.isEmpty
        else { throw changed }
        let reply = try guest.call(
          "file.append", ["uploadId": id, "offset": offset, "data": data.base64EncodedString()])
        guard integer(reply["written"]) == data.count,
          integer(reply["size"]) == offset + data.count
        else {
          throw BridgeError("short_write", "Guest did not confirm the complete file chunk.")
        }
        offset += data.count
      }
      var current = stat()
      guard fstat(fd, &current) == 0, current.st_size == source.st_size,
        current.st_mtimespec.tv_sec == source.st_mtimespec.tv_sec,
        current.st_mtimespec.tv_nsec == source.st_mtimespec.tv_nsec
      else { throw changed }
      let confirmation = try guest.call("file.commit", ["uploadId": id])
      guard integer(confirmation["size"]) == size else {
        throw BridgeError("invalid_reply", "Upload result unknown. Check the file in Windows.")
      }
      committed = true
      return offset
    }
  }

  public func get(_ name: String, remote: String, local: URL) throws -> Int {
    try access(name, guest: true) { _, paths in
      let guest = try Guest(paths.guest)
      return try writeNewFile(at: local) { handle in
        var offset = 0
        while true {
          let response = try guest.call(
            "file.read", ["path": remote, "offset": offset, "count": 1 << 20])
          guard let encoded = response["data"] as? String, let chunk = Data(base64Encoded: encoded),
            let eof = flag(response["eof"]), eof || !chunk.isEmpty, chunk.count <= 1 << 20
          else {
            throw BridgeError("invalid_chunk", "Invalid guest file data.")
          }
          try handle.write(contentsOf: chunk)
          offset += chunk.count
          if eof { break }
        }
        return offset
      }
    }
  }
}
