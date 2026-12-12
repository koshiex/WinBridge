import Foundation
import WinBridgeCore

let help = """
  winbridge — local Windows ARM virtual machines on Apple Silicon

    doctor | list
    create NAME [--iso FILE] [--tools FILE] [--cpus N] [--memory MIB] [--disk GIB]
    configure NAME [--graphics basic|dxmt] [--iso FILE|-] [--tools FILE|-]
                   [--network on|off] [--cpus N] [--memory MIB]
    status NAME | start NAME [--install] [--headless]
    stop NAME [--force] | eject NAME installer|tools
    screen NAME NEW.png | key NAME CHORD ... | boot-type NAME TEXT
    move NAME X Y | click NAME X Y [--right|--double] | drag NAME X1 Y1 X2 Y2 | scroll NAME X Y STEPS
    ping NAME | wait NAME [TIMEOUT_SECONDS] | studio NAME
    run NAME PROGRAM [ARG ...] | ps NAME SCRIPT [TIMEOUT_MS]
    type NAME TEXT | put NAME HOST GUEST | get NAME GUEST NEW_HOST
    ui NAME tree|wait|invoke|set [JSON_ARGS] | rpc NAME JSON_REQUEST

  wait polls ping for an interactive session (default 180 s). move never clicks.
  Use '-' for stdin instead of TEXT, SCRIPT, JSON_ARGS or JSON_REQUEST.
  Windows paths must be absolute. put replaces the guest file. Positive scroll is down.
  Operations return one JSON object. Exit codes: 0 success, 1 failure, 2 usage error.
  """

private func parse(_ values: [String], service: Bridge) throws -> Any {
  let usage = BridgeError("usage", "Invalid arguments. Run winbridge --help.")
  guard let command = values.first else { throw usage }
  if command == "doctor", values.count == 1 { return service.doctor() }
  if command == "list", values.count == 1 {
    let inventory = try service.inventory()
    let available = inventory.machines.map { machine -> JSONObject in
      [
        "name": machine.name, "status": (try? service.status(machine.name)) ?? "unavailable",
        "graphics": machine.graphics.rawValue, "cpus": machine.cpus, "memoryMiB": machine.memoryMiB,
        "diskGiB": machine.diskGiB,
      ]
    }
    return available + inventory.unavailable.map { ["name": $0, "status": "invalid_config"] }
  }
  guard values.count >= 2 else { throw usage }
  let vm = values[1]
  let args = Array(values.dropFirst(2))
  let n = args.count
  func number(_ index: Int) throws -> Int {
    guard args.indices.contains(index), let x = Int(args[index]) else { throw usage }
    return x
  }
  func text(_ index: Int) throws -> String {
    guard args.indices.contains(index) else { throw usage }
    if args[index] != "-" { return args[index] }
    let bytes = FileHandle.standardInput.readDataToEndOfFile()
    guard let s = String(data: bytes, encoding: .utf8) else {
      throw BridgeError("encoding", "Expected UTF-8.")
    }
    return s
  }
  func object(_ index: Int) throws -> JSONObject {
    let input = try text(index)
    guard let value = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? JSONObject
    else {
      throw usage
    }
    return value
  }
  func local(_ path: String) -> URL { URL(fileURLWithPath: path).standardizedFileURL }
  switch command {
  case "create", "configure":
    var machine = try command == "create" ? Machine.recommended(name: vm) : service.load(vm)
    guard n.isMultiple(of: 2), command == "create" || n > 0 else { throw usage }
    var flags = Set<String>()
    for i in stride(from: 0, to: n, by: 2) {
      guard flags.insert(args[i]).inserted else { throw usage }
      let value = args[i + 1]
      switch args[i] {
      case "--cpus": machine.cpus = try number(i + 1)
      case "--memory": machine.memoryMiB = try number(i + 1)
      case "--disk" where command == "create": machine.diskGiB = try number(i + 1)
      case "--iso": machine.installer = value == "-" ? nil : local(value).path
      case "--tools": machine.tools = value == "-" ? nil : local(value).path
      case "--network" where ["on", "off"].contains(value): machine.network = value == "on"
      case "--graphics":
        guard let graphics = Graphics(rawValue: value) else { throw usage }
        machine.graphics = graphics
      default: throw usage
      }
    }
    if command == "create" { return ["path": try service.create(machine).path] }
    try service.update(machine)
  case "status" where n == 0: return ["status": try service.status(vm)]
  case "start" where Set(args).isSubset(of: ["--install", "--headless"]) && Set(args).count == n:
    try service.start(
      vm, install: args.contains("--install"), headless: args.contains("--headless"))
    return ["status": "running"]
  case "stop" where n == 0:
    try service.shutdown(vm)
    return ["requested": "shutdown"]
  case "stop" where args == ["--force"]: try service.forceStop(vm)
  case "eject" where n == 1: try service.eject(vm, disk: args[0])
  case "screen" where n == 1:
    let url = local(args[0])
    let frame = try service.screenshot(vm, to: url)
    return ["path": url.path, "width": frame.width, "height": frame.height]
  case "key" where n > 0: try service.keys(vm, args)
  case "boot-type" where n == 1: try service.bootType(vm, text(0))
  case "move" where n == 2:
    try service.pointer(vm, x: number(0), y: number(1), button: nil)
  case "click" where n == 2 || (n == 3 && ["--right", "--double"].contains(args[2])):
    try service.pointer(
      vm, x: number(0), y: number(1), button: args.last == "--right" ? "right" : "left",
      count: args.last == "--double" ? 2 : 1)
  case "drag" where n == 4:
    try service.pointer(vm, x: number(0), y: number(1), dragTo: (number(2), number(3)))
  case "scroll" where n == 3:
    let clicks = try number(2)
    guard (-100...100).contains(clicks), clicks != 0 else { throw usage }
    try service.pointer(
      vm, x: number(0), y: number(1), button: clicks > 0 ? "wheel-down" : "wheel-up",
      count: abs(clicks))
  case "ping" where n == 0: return try service.rpc(vm, operation: "ping")
  case "wait" where n == 0: return try service.wait(vm)
  case "wait" where n == 1: return try service.wait(vm, timeoutSeconds: number(0))
  case "studio" where n == 0: return ["pid": try service.launch(vm, target: .studio)]
  case "ps" where (1...2).contains(n):
    return try service.rpc(
      vm, operation: "powershell",
      args: ["script": text(0), "timeoutMs": n == 2 ? number(1) : 30000])
  case "run" where n > 0:
    return try service.rpc(
      vm, operation: "run", args: ["path": args[0], "arguments": Array(args.dropFirst())])
  case "type" where n == 1: return try service.rpc(vm, operation: "type", args: ["text": text(0)])
  case "put" where n == 2:
    return ["bytes": try service.put(vm, local: local(args[0]), remote: args[1])]
  case "get" where n == 2:
    return ["bytes": try service.get(vm, remote: args[0], local: local(args[1]))]
  case "ui" where (1...2).contains(n) && ["tree", "wait", "invoke", "set"].contains(args[0]):
    return try service.rpc(vm, operation: "ui." + args[0], args: n == 2 ? object(1) : [:])
  case "rpc" where n == 1:
    let request = try object(0)
    guard let op = request["op"] as? String, let payload = request["args"] as? JSONObject else {
      throw usage
    }
    return try service.rpc(vm, operation: op, args: payload)
  default: throw usage
  }
  return ["name": vm]
}

private func emit(_ value: JSONObject) throws {
  var data = try JSONSerialization.data(
    withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys])
  data.append(10)
  try FileHandle.standardOutput.write(contentsOf: data)
}

let input = Array(CommandLine.arguments.dropFirst())
if input.isEmpty || ["-h", "--help", "help"].contains(input.first ?? "") {
  print(help)
  exit(0)
}
do {
  try emit(["ok": true, "result": parse(input, service: Bridge())])
} catch {
  let code = (error as? BridgeError)?.code ?? "failed"
  try? emit(["ok": false, "error": ["code": code, "message": error.localizedDescription]])
  exit(code == "usage" ? 2 : 1)
}
