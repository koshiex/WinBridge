import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// QEMU's P6 format works even if a QEMU build does not link libpng.
struct Framebuffer {
  let width: Int
  let height: Int
  let pixels: Data

  init(_ data: Data) throws {
    let bad = BridgeError("framebuffer", "Expected an RGB image from QEMU.")
    let header = data.prefix(128).split(
      separator: 10, maxSplits: 3, omittingEmptySubsequences: false)
    guard header.count == 4, header[0].elementsEqual("P6".utf8),
      header[2].elementsEqual("255".utf8)
    else { throw bad }
    let dims = String(decoding: header[1], as: UTF8.self).split(separator: " ")
    guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]),
      (1...16384).contains(w), (1...16384).contains(h),
      data.endIndex - header[3].startIndex == w * h * 3
    else { throw bad }
    width = w
    height = h
    pixels = data.suffix(w * h * 3)
  }

  func png() throws -> Data {
    let result = NSMutableData()
    guard let provider = CGDataProvider(data: pixels as CFData),
      let cg = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
        bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [],
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(
        result, UTType.png.identifier as CFString, 1, nil)
    else { throw BridgeError("encode", "Unable to create a PNG.") }
    CGImageDestinationAddImage(destination, cg, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw BridgeError("encode", "PNG encoding failed.")
    }
    return result as Data
  }
}

enum GuestKey {
  static func shortcut(_ combination: String) throws -> [String] {
    let aliases = ["win": "meta_l", "enter": "ret", "space": "spc", "escape": "esc"]
    let names = combination.lowercased().split(separator: "-", omittingEmptySubsequences: false)
      .map(String.init)
    guard (1...8).contains(names.count),
      names.allSatisfy({
        !$0.isEmpty && $0.utf8.count <= 32
          && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
      })
    else { throw BridgeError("invalid_key", "Use QEMU key names separated by hyphens.") }
    return names.map { aliases[$0] ?? $0 }
  }

  static func ascii(_ text: String) throws -> [[String]] {
    let regular = Array("1234567890-=[]\\;',./\u{60} \t\n")
    let shifted = Array("!@#$%^&*()_+{}|:\"<>?~")
    let keys = [
      "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "minus", "equal", "bracket_left",
      "bracket_right",
      "backslash", "semicolon", "apostrophe", "comma", "dot", "slash", "grave_accent", "spc", "tab",
      "ret",
    ]
    return try text.map { ch in
      if ch.isASCII && ch.isLetter {
        return ch.isUppercase ? ["shift", ch.lowercased()] : [String(ch)]
      }
      if let index = regular.firstIndex(of: ch) { return [keys[index]] }
      if let index = shifted.firstIndex(of: ch) { return ["shift", keys[index]] }
      throw BridgeError(
        "invalid_text",
        "Boot typing needs the US keyboard layout and ASCII. Use type after login for Unicode.")
    }
  }
}

enum Pointer {
  static func scale(_ pixel: Int, extent: Int) throws -> Int {
    guard (2...16384).contains(extent), (0..<extent).contains(pixel) else {
      throw BridgeError("invalid_position", "Coordinates must be inside the guest screen.")
    }
    return pixel * 32767 / (extent - 1)
  }

  static func button(_ name: String, down: Bool) -> JSONObject {
    ["type": "btn", "data": ["button": name, "down": down]]
  }

  static func motion(_ x: Int, _ y: Int) -> [JSONObject] {
    [
      ["type": "abs", "data": ["axis": "x", "value": x]],
      ["type": "abs", "data": ["axis": "y", "value": y]],
    ]
  }
}

extension Monitor {
  fileprivate func capture(_ paths: Paths) throws -> Framebuffer {
    let target = paths.run.appendingPathComponent(UUID().uuidString + ".ppm")
    defer { try? FileManager.default.removeItem(at: target) }
    try execute("screendump", ["filename": target.path], timeout: 15)
    return try Framebuffer(Data(contentsOf: target, options: .mappedIfSafe))
  }

  fileprivate func press(_ keys: [String]) throws {
    try execute("send-key", ["keys": keys.map { ["type": "qcode", "data": $0] }, "hold-time": 65])
    Thread.sleep(forTimeInterval: 0.09)
  }

  fileprivate func send(_ events: [JSONObject]) throws {
    try execute("input-send-event", ["events": events])
  }
}

extension Bridge {
  public func screenshot(_ name: String) throws -> (png: Data, width: Int, height: Int) {
    try access(name) { _, paths in
      let frame = try Monitor(paths.qmp).capture(paths)
      return (try frame.png(), frame.width, frame.height)
    }
  }

  public func screenshot(_ name: String, to url: URL) throws -> (width: Int, height: Int) {
    let frame = try screenshot(name)
    try writeNewFile(at: url) { try $0.write(contentsOf: frame.png) }
    return (frame.width, frame.height)
  }

  public func keys(_ name: String, _ combinations: [String]) throws {
    let events = try combinations.map(GuestKey.shortcut)
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      for event in events { try monitor.press(event) }
    }
  }

  public func bootType(_ name: String, _ text: String) throws {
    let events = try GuestKey.ascii(text)
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      for event in events { try monitor.press(event) }
    }
  }

  public func pointer(
    _ name: String, x: Int, y: Int, button: String? = "left", count: Int = 1,
    dragTo: (Int, Int)? = nil
  ) throws {
    let valid =
      button.map { ["left", "right", "wheel-up", "wheel-down"].contains($0) }
      ?? (dragTo == nil && count == 1)
    guard valid, (1...100).contains(count)
    else {
      throw BridgeError(
        "invalid_button", "Expected left, right, wheel-up or wheel-down with 1–100 events.")
    }
    try access(name) { _, paths in
      let monitor = try Monitor(paths.qmp)
      let screen = try monitor.capture(paths)
      let a = try Pointer.scale(x, extent: screen.width)
      let b = try Pointer.scale(y, extent: screen.height)
      guard let button else {
        try monitor.send(Pointer.motion(a, b))
        return
      }
      let c = try Pointer.scale(dragTo?.0 ?? x, extent: screen.width)
      let d = try Pointer.scale(dragTo?.1 ?? y, extent: screen.height)
      let up = Pointer.button(button, down: false)
      for _ in 0..<count {
        try monitor.send(Pointer.motion(a, b) + [Pointer.button(button, down: true)])
        do {
          if dragTo != nil {
            for step in 1...24 {
              Thread.sleep(forTimeInterval: 0.016)
              try monitor.send(Pointer.motion(a + (c - a) * step / 24, b + (d - b) * step / 24))
            }
          }
          Thread.sleep(forTimeInterval: 0.04)
          try monitor.send([up])
        } catch {
          try? monitor.send([up])
          throw error
        }
        if count > 1 { Thread.sleep(forTimeInterval: 0.05) }
      }
    }
  }
}
