import Foundation

extension Machine {
  public static func recommended(
    name: String, logicalProcessors: Int = ProcessInfo.processInfo.activeProcessorCount,
    physicalMemoryMiB: Int = Int(ProcessInfo.processInfo.physicalMemory >> 20)
  ) -> Machine {
    var vm = Machine(name: name)
    vm.cpus = min(vm.cpus, max(2, logicalProcessors / 2))
    vm.memoryMiB = min(vm.memoryMiB, max(4096, (physicalMemoryMiB / 2048) * 1024))
    return vm
  }
}

public enum LaunchTarget {
  case executable(String)
  case studio

  var request: (operation: String, arguments: JSONObject) {
    get throws {
      switch self {
      case .executable(let path):
        let drive = path.utf8.first ?? 0
        guard (65...90).contains(drive) || (97...122).contains(drive),
          path.dropFirst().hasPrefix(":\\"), path.lowercased().hasSuffix(".exe"),
          !path.contains(where: { $0.isNewline || $0 == "\0" || $0 == "\"" })
        else {
          throw BridgeError(
            "invalid_program", #"Введите полный путь к .exe, например C:\Windows\notepad.exe."#)
        }
        return ("run", ["path": path, "arguments": [String]()])
      case .studio:
        // Resolve only the fixed, per-user Standalone location in the guest.
        let script = #"""
          $ErrorActionPreference = 'Stop'
          $directory = Join-Path $env:LOCALAPPDATA 'Programs\Robin Platform\2.0.0\Studio'
          $file = Join-Path $directory 'Studio.exe'
          if (!(Test-Path -LiteralPath $file -PathType Leaf)) { exit 2 }
          Write-Output $directory
          """#
        return ("powershell", ["script": script])
      }
    }
  }

  static func studioArguments(_ result: JSONObject) throws -> JSONObject {
    // A GUI child may inherit redirected output handles. PowerShell only finds
    // the per-user installation. Guest starts the application independently.
    guard let code = result["exitCode"] as? NSNumber, CFGetTypeID(code) != CFBooleanGetTypeID(),
      code == 0,
      let output = result["stdout"] as? String
    else { throw studioError }
    let directory = output.trimmingCharacters(in: .newlines)
    guard directory.hasSuffix(#"\Programs\Robin Platform\2.0.0\Studio"#),
      var args = try? executable(directory + #"\Studio.exe"#).request.arguments
    else {
      throw studioError
    }
    args["workingDirectory"] = directory
    return args
  }

  private static let studioError = BridgeError(
    "launch_failed",
    "Не удалось найти ROBIN Studio. Убедитесь, что Studio установлена для текущего пользователя Windows."
  )
}

extension Bridge {
  @discardableResult
  public func launch(_ name: String, target: LaunchTarget) throws -> Int {
    let request = try target.request
    var result = try rpc(name, operation: request.operation, args: request.arguments)
    if case .studio = target {
      result = try rpc(name, operation: "run", args: LaunchTarget.studioArguments(result))
    }
    guard let pid = result["pid"] as? NSNumber, CFGetTypeID(pid) != CFBooleanGetTypeID(),
      let value = pid as? Int, value > 0
    else {
      throw BridgeError("invalid_reply", "Нет подтверждения запуска программы.")
    }
    return value
  }
}

extension Monitor {
  static func validateWindow(_ name: String, identity: JSONObject, display: JSONObject) throws {
    guard identity["name"] as? String == name else {
      throw BridgeError("wrong_machine", "Монитор принадлежит другой виртуальной машине.")
    }
    guard display["type"] as? String == "cocoa" else {
      throw BridgeError("no_window", "Эта машина запущена без графического окна.")
    }
  }
}

extension Bridge {
  public func windowPID(_ name: String) throws -> pid_t {
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      try Monitor.validateWindow(
        name, identity: monitor.execute("query-name"),
        display: monitor.execute("query-display-options"))
      return try monitor.socket.peerPID()
    }
  }
}
