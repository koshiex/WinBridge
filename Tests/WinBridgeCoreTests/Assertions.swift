import Testing

@testable import WinBridgeCore

func expectBridgeError<T>(
  _ code: String, sourceLocation: SourceLocation = #_sourceLocation, _ action: () throws -> T
) {
  let error = #expect(throws: BridgeError.self, sourceLocation: sourceLocation) { try action() }
  if let error { #expect(error.code == code, sourceLocation: sourceLocation) }
}
