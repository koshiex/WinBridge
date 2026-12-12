import Darwin
import Foundation

func locked<T>(_ path: URL, _ action: () throws -> T) throws -> T {
  let fd = open(path.path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw BridgeError("lock_failed", "Cannot open \(path.lastPathComponent).") }
  defer { close(fd) }
  guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
    throw BridgeError("busy", "Another client is using this VM channel. Try again shortly.")
  }
  return try action()
}

struct Engine {
  let prefix: URL
  var binary: URL { prefix.appendingPathComponent("bin/qemu-system-aarch64") }
  var firmware: URL { prefix.appendingPathComponent("share/qemu/edk2-aarch64-secure-code.fd") }
  var vars: URL { prefix.appendingPathComponent("share/qemu/edk2-arm-secure-vars.fd") }
  static let brew = URL(fileURLWithPath: "/opt/homebrew")
  static let swtpm = brew.appendingPathComponent("bin/swtpm")
  var imageTool: URL { prefix.appendingPathComponent("bin/qemu-img") }

  init(home: URL) {
    if let override = ProcessInfo.processInfo.environment["WINBRIDGE_RUNTIME"],
      override.hasPrefix("/")
    {
      prefix = URL(fileURLWithPath: override, isDirectory: true)
    } else {
      prefix = home.appendingPathComponent("Runtime")
    }
  }

  func environment(_ graphics: Graphics) -> [String: String] {
    var result = ProcessInfo.processInfo.environment.filter {
      ["HOME", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME", "PATH", "__CF_USER_TEXT_ENCODING"]
        .contains($0.key)
    }
    if ProcessInfo.processInfo.environment["WINBRIDGE_FRAME_PROBE"] == "1" {
      result["WINBRIDGE_FRAME_PROBE"] = "1"
    }
    if graphics == .dxmt {
      result["NPT_BACKEND"] = "dxmt"
      for key in ["NPT_D3D11_LIBRARY_PATH", "NPT_DXGI_LIBRARY_PATH", "NPT_D3D12_LIBRARY_PATH"] {
        result[key] = prefix.appendingPathComponent("lib/libdxmt-native.dylib").path
      }
      result["ANGLE_DEFAULT_PLATFORM"] = "metal"
      result["DYLD_FALLBACK_LIBRARY_PATH"] = prefix.appendingPathComponent("lib").path
      result["RENDER_SERVER_EXEC_PATH"] =
        prefix.appendingPathComponent("libexec/virgl_render_server").path
    }
    return result
  }

  func check(_ graphics: Graphics) throws {
    let fm = FileManager.default
    for url in [imageTool, Self.swtpm, binary] where !fm.isExecutableFile(atPath: url.path) {
      throw BridgeError("missing_runtime", "Missing executable: \(url.path)")
    }
    var files = [vars, firmware]
    if graphics == .dxmt {
      files += ["lib/libdxmt-native.dylib", "libexec/virgl_render_server"].map {
        prefix.appendingPathComponent($0)
      }
    }
    for url in files where !fm.isReadableFile(atPath: url.path) {
      throw BridgeError("missing_runtime", "Missing component: \(url.path)")
    }
  }

  static func capture(_ tool: URL, _ args: [String], environment: [String: String]? = nil) throws
    -> String
  {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = tool
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    process.environment = environment
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
      throw BridgeError("engine_failed", "\(tool.lastPathComponent): \(text.suffix(800))")
    }
    return text
  }
}

public final class Bridge {
  public let home: URL
  public init(home: URL? = nil) { self.home = home ?? Paths.defaultHome }
  private var machines: URL { home.appendingPathComponent("VMs") }

  public func doctor() -> JSONObject {
    var report: JSONObject = [:]
    for mode in Graphics.allCases {
      let engine = Engine(home: home)
      do {
        try engine.check(mode)
        let env = engine.environment(mode)
        let version = try Engine.capture(engine.binary, ["--version"], environment: env)
        let accelerators = try Engine.capture(engine.binary, ["-accel", "help"], environment: env)
        guard accelerators.contains("hvf") else {
          throw BridgeError("no_hvf", "Hardware virtualization is unavailable.")
        }
        if mode == .dxmt {
          let help = try Engine.capture(
            engine.binary, ["-device", "virtio-ramfb-gl,help"], environment: env)
          guard help.contains("neptune") else {
            throw BridgeError("no_neptune", "This QEMU lacks Neptune.")
          }
        }
        report[mode.rawValue] = [
          "available": true, "version": String(version.split(separator: "\n").first ?? ""),
        ]
      } catch {
        report[mode.rawValue] = ["available": false, "reason": error.localizedDescription]
      }
    }
    return report
  }

  public func list() throws -> [Machine] {
    try inventory().machines
  }

  public func inventory() throws -> (machines: [Machine], unavailable: [String]) {
    let fm = FileManager.default
    guard fm.fileExists(atPath: machines.path) else { return ([], []) }
    let dirs = try fm.contentsOfDirectory(
      at: machines, includingPropertiesForKeys: [], options: .skipsHiddenFiles)
    var valid = [Machine]()
    var unavailable = [String]()
    for directory in dirs
    where fm.fileExists(atPath: directory.appendingPathComponent("machine.json").path) {
      do {
        valid.append(try load(directory.lastPathComponent))
      } catch {
        // One unreadable machine or a backup must not hide unrelated VMs.
        unavailable.append(directory.lastPathComponent)
      }
    }
    return (valid.sorted { $0.name < $1.name }, unavailable.sorted())
  }

  public func load(_ name: String) throws -> Machine {
    try Machine(name: name).validate()
    let paths = Paths(home: home, name: name)
    guard FileManager.default.fileExists(atPath: paths.config.path) else {
      throw BridgeError("unknown_machine", "No machine named \(name).")
    }
    try ensurePrivate(paths.dir)
    let machine = try JSONDecoder().decode(Machine.self, from: Data(contentsOf: paths.config))
    try machine.validate()
    guard machine.name == name else {
      throw BridgeError("invalid_config", "The machine name does not match its directory.")
    }
    return machine
  }

  func save(_ machine: Machine, to paths: Paths) throws {
    try machine.validate()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(machine).write(to: paths.config, options: .atomic)
  }

  func checkISO(_ path: String?) throws {
    guard let path else { return }
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.isReadableFile(atPath: path),
      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    else {
      throw BridgeError("missing_iso", "ISO not readable: \(path)")
    }
  }

  @discardableResult
  public func create(_ machine: Machine) throws -> URL {
    try machine.validate()
    try checkISO(machine.installer)
    try checkISO(machine.tools)
    let engine = Engine(home: home)
    try engine.check(machine.graphics)
    try ensurePrivate(home)
    try ensurePrivate(machines)
    let paths = Paths(home: home, name: machine.name)
    guard mkdir(paths.dir.path, 0o700) == 0 else {
      throw BridgeError(
        "create_failed", "Cannot create a new VM folder: \(String(cString:strerror(errno)))")
    }
    do {
      try ensurePrivate(paths.tpmState)
      try FileManager.default.copyItem(at: engine.vars, to: paths.efi)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: paths.efi.path)
      _ = try Engine.capture(
        engine.imageTool, ["create", "-f", "qcow2", paths.disk.path, "\(machine.diskGiB)G"])
      try save(machine, to: paths)
      return paths.dir
    } catch {
      // Only this invocation could create the directory. Never remove a pre-existing VM.
      try? FileManager.default.removeItem(at: paths.dir)
      throw error
    }
  }
}
