import Darwin
import Foundation

// Screenshots and guest downloads may contain sensitive data. Publish the
// completed file atomically without following or replacing a destination.
func writeNewFile<T>(at destination: URL, _ write: (FileHandle) throws -> T) throws -> T {
  let temp = destination.deletingLastPathComponent().appendingPathComponent(
    ".winbridge-" + UUID().uuidString)
  let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw BridgeError("destination", "Cannot create a temporary file.") }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  do {
    let result = try write(handle)
    try handle.close()
    guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
      if errno == EEXIST { throw CocoaError(.fileWriteFileExists) }
      throw BridgeError(
        "destination", "Cannot save the new file: \(String(cString: strerror(errno)))")
    }
    return result
  } catch {
    try? handle.close()
    unlink(temp.path)
    throw error
  }
}
