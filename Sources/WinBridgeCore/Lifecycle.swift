import Darwin
import Foundation

extension Bridge {
  func access<T>(_ name: String, guest: Bool = false, _ action: (Machine, Paths) throws -> T) throws
    -> T
  {
    let paths = Paths(home: home, name: name)
    _ = try load(name)
    try ensurePrivate(paths.run)
    return try locked(paths.run.appendingPathComponent(guest ? "guest.lock" : "control.lock")) {
      try action(load(name), paths)
    }
  }

  public func update(_ machine: Machine) throws {
    try access(machine.name) { old, paths in
      guard old.diskGiB == machine.diskGiB else {
        throw BridgeError("size_fixed", "Disk resizing is not supported.")
      }
      try requireStopped(paths)
      if machine.installer != old.installer { try checkISO(machine.installer) }
      if machine.tools != old.tools { try checkISO(machine.tools) }
      try save(machine, to: paths)
    }
  }

  private func absent(_ path: URL) -> Bool {
    var info = stat()
    return lstat(path.path, &info) != 0 && errno == ENOENT
  }

  private func requireStopped(_ paths: Paths) throws {
    let inUse = BridgeError("in_use", "The VM is still in use. Check its status before retrying.")
    guard absent(paths.tpm) else { throw inUse }
    if absent(paths.qmp) { return }

    // A crashed QEMU can leave a named socket on disk. Require a definitive refusal,
    // a disconnected TPM and the same user-owned socket under the per-VM lock.
    var before = stat()
    guard lstat(paths.qmp.path, &before) == 0, before.st_mode & S_IFMT == S_IFSOCK,
      before.st_uid == getuid()
    else { throw inUse }
    do {
      _ = try JSONSocket(paths.qmp)
      throw inUse
    } catch let error as BridgeError where error.code == "connection_refused" {
      var after = stat()
      guard absent(paths.tpm), lstat(paths.qmp.path, &after) == 0,
        before.st_ino == after.st_ino, before.st_dev == after.st_dev,
        after.st_mode & S_IFMT == S_IFSOCK, unlink(paths.qmp.path) == 0
      else { throw inUse }
    }
  }

  public func status(_ name: String) throws -> String {
    try access(name) { _, paths in
      if absent(paths.qmp) { return absent(paths.tpm) ? "stopped" : "stopping" }
      do {
        let state = try Monitor(paths.qmp).execute("query-status")
        return state["status"] as? String ?? "unknown"
      } catch let error as BridgeError where error.code == "connection_refused" && absent(paths.tpm)
      {
        return "stopped"
      }
    }
  }

  public func shutdown(_ name: String) throws {
    if try requestGuestShutdown(name) { return }
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      try monitor.execute("system_powerdown")
    }
  }

  /// Issue an explicit emergency stop. This can lose guest writes.
  public func forceStop(_ name: String) throws {
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      try monitor.execute("quit")
    }
  }

  public func eject(_ name: String, disk: String) throws {
    guard ["installer", "tools"].contains(disk) else {
      throw BridgeError("invalid_device", "Only installer and tools media can be ejected.")
    }
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      try monitor.execute("eject", ["device": disk])
    }
  }

  public func start(_ name: String, install: Bool = false, headless: Bool = false) throws {
    try access(name) { machine, paths in
      try requireStopped(paths)
      if install { try checkISO(machine.installer) }
      try checkISO(machine.tools)
      guard machine.cpus <= ProcessInfo.processInfo.activeProcessorCount,
        UInt64(machine.memoryMiB) << 20 < ProcessInfo.processInfo.physicalMemory
      else {
        throw BridgeError("resources", "This configuration exceeds this Mac's available resources.")
      }
      let engine = Engine(home: home)
      try engine.check(machine.graphics)
      let env = engine.environment(machine.graphics)
      let tpmOptions = try Engine.capture(
        engine.binary, ["-device", "tpm-tis-device,help"], environment: env)
      let args = try machine.arguments(
        paths, firmware: engine.firmware.path, install: install,
        headless: headless, supportsPPI: tpmOptions.contains("ppi="))
      let log = try openLog(paths.log)
      defer { try? log.close() }
      let tpm = Process()
      let qemu = Process()
      for process in [tpm, qemu] {
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        process.environment = env
      }
      tpm.executableURL = Engine.swtpm
      tpm.currentDirectoryURL = paths.tpmState
      tpm.arguments = [
        "socket", "--tpm2", "--tpmstate", "dir=.,lock",
        "--ctrl", "type=unixio,path=\(paths.tpm.path),mode=0600,terminate",
      ]
      qemu.executableURL = engine.binary
      qemu.currentDirectoryURL = paths.dir
      qemu.arguments = args
      try tpm.run()
      do {
        try awaitSocket(paths.tpm, process: tpm, log: paths.log)
        try qemu.run()
        try awaitSocket(paths.qmp, process: qemu, log: paths.log)
        let result = try Monitor(paths.qmp).execute("query-status")
        guard result["running"] as? Bool == true else {
          throw BridgeError("not_running", "The virtual CPU did not start. See \(paths.log.path).")
        }
      } catch {
        if !qemu.isRunning && tpm.isRunning { tpm.terminate() }
        // Never unconditionally kill a VM on a client timeout.
        throw error
      }
    }
  }

  private func openLog(_ path: URL) throws -> FileHandle {
    let fd = open(path.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_TRUNC | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw BridgeError("log", "Cannot open console.log.") }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private func awaitSocket(_ url: URL, process: Process, log: URL) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    while ProcessInfo.processInfo.systemUptime < deadline {
      guard process.isRunning else {
        throw BridgeError(
          "startup",
          "\(process.executableURL?.lastPathComponent ?? "VM") exited with code \(process.terminationStatus). See \(log.path)."
        )
      }
      var st = stat()
      if lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK { return }
      Thread.sleep(forTimeInterval: 0.05)
    }
    throw BridgeError("timeout", "Timed out waiting for \(url.lastPathComponent). See \(log.path).")
  }
}
