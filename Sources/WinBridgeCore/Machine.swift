import CryptoKit
import Foundation

public struct BridgeError: LocalizedError {
  public let code: String
  public let message: String
  public var errorDescription: String? { message }
  public init(_ code: String, _ message: String) {
    self.code = code
    self.message = message
  }
}

public enum Graphics: String, Codable, CaseIterable {
  case basic, dxmt
}

public struct Machine: Codable, Identifiable {
  public var id: String { name }
  public var name: String
  public var cpus = 6
  public var memoryMiB = 12288
  public var diskGiB = 100
  public var graphics: Graphics = .basic
  public var installer: String?
  public var tools: String?
  public var network = true

  public init(name: String) { self.name = name }

  public func validate() throws {
    guard !name.isEmpty, name.utf8.count <= 40, name.first != "-",
      name.utf8.allSatisfy({
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
          || $0 == 95
      })
    else {
      throw BridgeError(
        "invalid_name",
        "Use 1–40 letters A–Z, digits, underscores or hyphens. Do not start with a hyphen.")
    }
    guard (2...32).contains(cpus), (4096...131072).contains(memoryMiB),
      (64...4096).contains(diskGiB)
    else {
      throw BridgeError(
        "invalid_resources", "Choose 2–32 vCPUs, 4096–131072 MiB RAM and 64–4096 GiB of storage.")
    }
    for path in [installer, tools].compactMap({ $0 }) {
      guard path.hasPrefix("/"), path.lowercased().hasSuffix(".iso"), !path.contains("\0") else {
        throw BridgeError("invalid_iso", "Choose an ISO by its absolute path.")
      }
    }
  }

  func arguments(
    _ paths: Paths, firmware: String, install: Bool, headless: Bool,
    supportsPPI: Bool = true
  ) throws -> [String] {
    try validate()
    guard !(headless && graphics == .dxmt) else {
      throw BridgeError("display_required", "DXMT requires the Cocoa window.")
    }
    guard !install || installer != nil else {
      throw BridgeError("missing_iso", "Select a Windows ARM64 ISO first.")
    }
    let screen =
      graphics == .basic ? "virtio-ramfb" : "virtio-ramfb-gl,hostmem=8G,blob=true,neptune=true"
    let display =
      graphics == .basic
      ? (headless ? "none" : "cocoa,zoom-to-fit=on,zoom-interpolation=on")
      : "cocoa,gl=es,zoom-to-fit=on,zoom-interpolation=on"
    let tpm = "tpm-tis-device,tpmdev=t0" + (supportsPPI ? ",ppi=off" : "")
    // Triton maps its shared D3D command rings at 4 KiB boundaries. On a
    // 16 KiB host, HVF otherwise rejects the GPU aperture after driver load.
    let accelerator = graphics == .dxmt ? "hvf,ipa-granule-size=4096" : "hvf"
    var args = [
      "-name", name, "-machine", "virt,gic-version=3", "-accel", accelerator, "-cpu", "host",
      "-smp", "cpus=\(cpus),sockets=1,cores=\(cpus),threads=1", "-m", "\(memoryMiB)",
      "-nodefaults", "-monitor", "none", "-serial", "none", "-rtc", "base=localtime",
      "-qmp", "unix:\(paths.qmp.path.qemuValue),server=on,wait=off",
      "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=\(firmware.qemuValue)",
      "-drive", "if=pflash,format=raw,unit=1,file=\(paths.efi.path.qemuValue)",
      "-drive",
      "if=none,id=system,format=qcow2,discard=unmap,detect-zeroes=unmap,file=\(paths.disk.path.qemuValue)",
      "-device", "nvme,drive=system,serial=winbridge,bootindex=1",
      "-chardev", "socket,id=tpm,path=\(paths.tpm.path.qemuValue)",
      "-tpmdev", "emulator,id=t0,chardev=tpm", "-device", tpm,
      "-device", "virtio-serial-pci,id=wbserial",
      "-chardev", "socket,id=guest,path=\(paths.guest.path.qemuValue),server=on,wait=off",
      "-device", "virtserialport,bus=wbserial.0,chardev=guest,name=org.winbridge.agent",
      "-device", "qemu-xhci,id=usb", "-device", "usb-kbd,bus=usb.0", "-device",
      "usb-tablet,bus=usb.0",
      "-device", screen, "-display", display,
    ]
    if network {
      args += ["-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0"]
    }
    func cd(_ id: String, _ path: String, _ index: Int) {
      args += [
        "-drive", "if=none,id=\(id),media=cdrom,readonly=on,format=raw,file=\(path.qemuValue)",
        "-device", "usb-storage,bus=usb.0,removable=on,drive=\(id),bootindex=\(index)",
      ]
    }
    if install, let installer { cd("installer", installer, 2) }
    if let tools { cd("tools", tools, 3) }
    return args
  }
}

extension String {
  fileprivate var qemuValue: String { replacingOccurrences(of: ",", with: ",,") }
}

struct Paths {
  static var defaultHome: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/WinBridge")
  }

  let home: URL
  let dir: URL
  let run: URL

  init(home: URL, name: String) {
    self.home = home
    dir = home.appendingPathComponent("VMs").appendingPathComponent(name)
    // macOS sun_path has just 104 bytes, even for deep application support paths.
    let digest = SHA256.hash(data: Data(dir.path.utf8)).prefix(12).map {
      String(format: "%02x", $0)
    }.joined()
    run = URL(fileURLWithPath: "/private/tmp/wb-\(getuid())-\(digest)", isDirectory: true)
  }

  var config: URL { dir.appendingPathComponent("machine.json") }
  var disk: URL { dir.appendingPathComponent("windows.qcow2") }
  var efi: URL { dir.appendingPathComponent("efi.fd") }
  var tpmState: URL { dir.appendingPathComponent("tpm") }
  var log: URL { dir.appendingPathComponent("console.log") }
  var qmp: URL { run.appendingPathComponent("control.sock") }
  var guest: URL { run.appendingPathComponent("guest.sock") }
  var tpm: URL { run.appendingPathComponent("tpm.sock") }
}

func ensurePrivate(_ directory: URL) throws {
  let made = mkdir(directory.path, 0o700)
  var st = stat()
  guard made == 0 || errno == EEXIST, lstat(directory.path, &st) == 0,
    (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0
  else {
    throw BridgeError(
      "unsafe_directory", "Expected a private directory owned by you (0700): \(directory.path)")
  }
}
