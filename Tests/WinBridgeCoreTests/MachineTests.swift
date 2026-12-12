import Foundation
import Testing

@testable import WinBridgeCore

struct MachineTests {
  @Test func nameCannotEscapeStorageOrInjectOptions() throws {
    for name in [
      "", ".", "..", "../guest", "/tmp/foo", "a,b", "-help", "a\n",
      String(repeating: "x", count: 41),
    ] {
      expectBridgeError("invalid_name") { try Machine(name: name).validate() }
    }
    try Machine(name: "Office-1").validate()
  }

  @Test func resourceLimitsCheckedOnRead() {
    var machine = Machine(name: "test")
    machine.memoryMiB = 16
    expectBridgeError("invalid_resources") { try machine.validate() }
    machine.memoryMiB = 8192
    machine.cpus = 0
    expectBridgeError("invalid_resources") { try machine.validate() }
  }

  @Test func launchIsNativeAndLocalOnly() throws {
    let paths = Paths(home: URL(fileURLWithPath: "/tmp/Private Test,Disk"), name: "test")
    var machine = Machine(name: "test")
    machine.installer = "/tmp/a,b.iso"
    let args = try machine.arguments(
      paths, firmware: "/path/code.fd", install: true, headless: false)
    #expect(args.contains("host"))
    #expect(args.contains("hvf"))
    #expect(args.contains("cocoa,zoom-to-fit=on,zoom-interpolation=on"))
    #expect(args.contains(where: { $0.contains("file=/tmp/a,,b.iso") }))
    #expect(args.contains(where: { $0.contains("org.winbridge.agent") }))
    #expect(args.contains(where: { $0.contains("tpm-tis-device") }))
    #expect(
      !args.contains(where: { $0.contains("tcp:") || $0.contains("hostfwd") || $0.contains("tcg") })
    )
    let normal = try machine.arguments(
      paths, firmware: "/path/code.fd", install: false, headless: false)
    #expect(!normal.contains(where: { $0.contains("a,,b.iso") }))
  }

  @Test func graphicsMustBeExplicit() throws {
    let paths = Paths(home: URL(fileURLWithPath: "/tmp/root"), name: "test")
    var machine = Machine(name: "test")
    let basic = try machine.arguments(paths, firmware: "/code.fd", install: false, headless: false)
    #expect(basic.contains("virtio-ramfb"))
    machine.graphics = .dxmt
    let gpu = try machine.arguments(paths, firmware: "/code.fd", install: false, headless: false)
    let accel = try #require(gpu.firstIndex(of: "-accel"))
    #expect(gpu.dropFirst(accel + 1).first == "hvf,ipa-granule-size=4096")
    #expect(gpu.contains(where: { $0.contains("neptune=true") }))
    #expect(gpu.contains("cocoa,gl=es,zoom-to-fit=on,zoom-interpolation=on"))
    expectBridgeError("display_required") {
      try machine.arguments(paths, firmware: "/code.fd", install: false, headless: true)
    }
  }

  @Test func inclusiveResourceAndNameBoundaries() throws {
    var machine = Machine(name: String(repeating: "x", count: 40))
    let limits: [(WritableKeyPath<Machine, Int>, ClosedRange<Int>)] = [
      (\.cpus, 2...32), (\.memoryMiB, 4096...131072), (\.diskGiB, 64...4096),
    ]
    for (key, range) in limits {
      for value in [range.lowerBound - 1, range.upperBound + 1] {
        machine[keyPath: key] = value
        expectBridgeError("invalid_resources") { try machine.validate() }
      }
      for value in [range.lowerBound, range.upperBound] {
        machine[keyPath: key] = value
        try machine.validate()
      }
    }
  }

  @Test func bothMediaPathsMustBeAbsoluteISOs() throws {
    for key in [\Machine.installer, \Machine.tools] {
      var machine = Machine(name: "test")
      for path in ["./local.iso", "file:///tmp/boot.iso", "/tmp/boot.iso.exe", "/tmp/\0.iso"] {
        machine[keyPath: key] = path
        expectBridgeError("invalid_iso") { try machine.validate() }
      }
      machine[keyPath: key] = "/tmp/Windows 11.ISO"
      try machine.validate()
    }
  }

  @Test func headlessOfflineBootWithToolsAndLegacyTPM() throws {
    let paths = Paths(home: URL(fileURLWithPath: "/tmp/Private Test,Disk"), name: "test")
    var machine = Machine(name: "test")
    machine.network = false
    machine.tools = "/tmp/guest,tools.iso"
    expectBridgeError("missing_iso") {
      try machine.arguments(paths, firmware: "/tmp/code.fd", install: true, headless: true)
    }
    let args = try machine.arguments(
      paths, firmware: "/tmp/a,b.fd", install: false, headless: true, supportsPPI: false)
    #expect(!args.contains("-netdev"))
    #expect(!args.contains(where: { $0.contains("virtio-net") || $0.contains("ppi=") }))
    #expect(args.contains("tpm-tis-device,tpmdev=t0"))
    let displayIndex = try #require(args.firstIndex(of: "-display"))
    #expect(args.dropFirst(displayIndex + 1).first == "none")
    #expect(args.contains(where: { $0.hasSuffix("file=/tmp/a,,b.fd") }))
    #expect(args.contains(where: { $0.contains("Private Test,,Disk") }))
    #expect(
      args.contains(where: {
        $0.contains("readonly=on") && $0.hasSuffix("file=/tmp/guest,,tools.iso")
      }))
  }

  @Test func caseDistinctMachinesHaveIndependentSockets() {
    let home = URL(fileURLWithPath: "/tmp/home")
    let office = Paths(home: home, name: "Office")
    let lower = Paths(home: home, name: "office")
    #expect(office.qmp != lower.qmp)
    #expect(office.guest != lower.guest)
    #expect(office.tpm != lower.tpm)
  }

  @Test func longStorageNamesUseShortIndependentSockets() {
    let home = URL(fileURLWithPath: "/tmp/" + String(repeating: "д", count: 90))
    let paths = Paths(home: home, name: "test")
    #expect(paths.run == Paths(home: home, name: "test").run)
    #expect(paths.run != Paths(home: home, name: "other").run)
    #expect(paths.run != Paths(home: home.appendingPathComponent("other"), name: "test").run)
    let sockets = Set([paths.qmp, paths.guest, paths.tpm])
    #expect(sockets.count == 3)
    for socket in sockets {
      #expect(socket.path.utf8CString.count <= MemoryLayout.size(ofValue: sockaddr_un().sun_path))
    }
  }
}
