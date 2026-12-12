import Foundation
import Testing

@testable import WinBridgeCore

struct InputTests {
  @Test func framebuffer() throws {
    let header = Data("P6\n2 1\n255\n".utf8)
    let pixels = Data([10, 32, 255, 2, 32, 10])
    let image = try Framebuffer(header + pixels)
    #expect(image.width == 2)
    #expect(image.height == 1)
    #expect(image.pixels == pixels)
    #expect(try Array(image.png().prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
    expectBridgeError("framebuffer") { try Framebuffer(header) }
    expectBridgeError("framebuffer") { try Framebuffer(Data("P6\n-1 99999\n255\n".utf8)) }
  }

  @Test func tabletEdgesAndBounds() throws {
    #expect(try Pointer.scale(1919, extent: 1920) == 32767)
    #expect(try Pointer.scale(0, extent: 1920) == 0)
    expectBridgeError("invalid_position") { try Pointer.scale(-1, extent: 1920) }
    expectBridgeError("invalid_position") { try Pointer.scale(1920, extent: 1920) }
  }

  @Test func keysAreCheckedBeforeSending() throws {
    #expect(try GuestKey.shortcut("win-r") == ["meta_l", "r"])
    #expect(
      try GuestKey.ascii("aB4!:") == [
        ["a"], ["shift", "b"], ["4"], ["shift", "1"], ["shift", "semicolon"],
      ])
    expectBridgeError("invalid_text") { try GuestKey.ascii("ZЖ") }
    expectBridgeError("invalid_key") { try GuestKey.shortcut("") }
  }

  @Test func framebufferAcceptsNonzeroDataOffset() throws {
    let buffer = Data("prefixP6\n1 1\n255\n".utf8) + Data([10, 0, 255])
    let image = try Framebuffer(buffer.dropFirst(6))
    #expect(Array(image.pixels) == [10, 0, 255])
  }

  @Test func invalidShortcutCannotSendAGuestKey() {
    for key in [
      "win-ж", "win--r", "-a", "shift-", "a-b-c-d-e-f-g-h-i", String(repeating: "x", count: 33),
    ] {
      expectBridgeError("invalid_key") { try GuestKey.shortcut(key) }
    }
  }

  @Test func framebufferRequiresExactPixelCountAndRGBEncoding() {
    for header in ["P3\n1 1\n255\n", "P6\n1 1\n65535\n", "P6\n0 1\n255\n", "P6\n16385 1\n255\n"] {
      expectBridgeError("framebuffer") { try Framebuffer(Data(header.utf8) + Data([10, 0, 255])) }
    }
    for count in [2, 4] {
      let frame = Data("P6\n1 1\n255\n".utf8) + Data(repeating: 0, count: count)
      expectBridgeError("framebuffer") { try Framebuffer(frame) }
    }
  }

  @Test func supportedPointerResolutions() throws {
    #expect(try Pointer.scale(1, extent: 2) == 32767)
    #expect(try Pointer.scale(16383, extent: 16384) == 32767)
    for extent in [Int.min, 0, 1, 16385, Int.max] {
      expectBridgeError("invalid_position") { try Pointer.scale(0, extent: extent) }
    }
  }
}
