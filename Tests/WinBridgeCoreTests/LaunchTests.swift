import Foundation
import Testing

@testable import WinBridgeCore

struct LaunchTests {
  @Test func adaptiveDefaultsFitSmallMacs() throws {
    let small = Machine.recommended(name: "Tiny", logicalProcessors: 4, physicalMemoryMiB: 8192)
    #expect(small.cpus == 2)
    #expect(small.memoryMiB == 4096)
    try small.validate()
    let large = Machine.recommended(name: "Big", logicalProcessors: 14, physicalMemoryMiB: 49152)
    #expect(large.cpus == 6)
    #expect(large.memoryMiB == 12288)
    try large.validate()
  }

  @Test func localPathsAndArgumentsAreSeparate() throws {
    let path = #"C:\Program Files\My App\test.exe"#
    let data = try LaunchTarget.executable(path).request
    #expect(data.operation == "run")
    #expect(data.arguments["path"] as? String == path)
    #expect((data.arguments["arguments"] as? [String])?.isEmpty == true)
    for invalid in [
      "", "x", #"C:\Program\a.exe -args"#, #"\\server\share\app.exe"#, #"C:\Tools\test.cmd"#,
    ] {
      expectBridgeError("invalid_program") { try LaunchTarget.executable(invalid).request }
    }
  }

  @Test func studioResolvesInGuestAndRunsOutsidePowerShell() throws {
    let lookup = try LaunchTarget.studio.request
    #expect(lookup.operation == "powershell")
    let script = try #require(lookup.arguments["script"] as? String)
    #expect(script.contains("$env:LOCALAPPDATA"))
    #expect(!script.contains("Start-Process"))
    let path = #"C:\Users\Демо\AppData\Local\Programs\Robin Platform\2.0.0\Studio"#
    let args = try LaunchTarget.studioArguments(["exitCode": 0, "stdout": path + "\r\n"])
    #expect(args["path"] as? String == path + #"\Studio.exe"#)
    #expect(args["workingDirectory"] as? String == path)
    #expect((args["arguments"] as? [String])?.isEmpty == true)
    for result: JSONObject in [
      ["exitCode": 2, "stdout": path], ["exitCode": 0], ["exitCode": 0, "stdout": ""],
      ["exitCode": 0, "stdout": path + "\r\n" + path],
      ["exitCode": 0, "stdout": #"\\host\share\Studio"#],
    ] {
      expectBridgeError("launch_failed") { try LaunchTarget.studioArguments(result) }
    }
  }
}
