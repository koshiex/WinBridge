import AppKit
import SwiftUI
import WinBridgeCore

@main
struct WinBridgeApp: App {
  @StateObject private var library = Library()

  var body: some Scene {
    Window("WinBridge", id: "library") {
      LibraryView()
        .environmentObject(library)
        .frame(minWidth: 760, minHeight: 540)
    }
    .defaultSize(width: 910, height: 630)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("Новая машина…") {
          library.editing = EditSession(new: true, machine: Machine.recommended(name: "Windows"))
        }
        .keyboardShortcut("n")
        .disabled(library.busy || library.editing != nil)
      }
    }
  }
}

struct EditSession: Identifiable {
  let id = UUID()
  let new: Bool
  var machine: Machine
}

@MainActor
final class Library: ObservableObject {
  @Published var machines: [Machine] = []
  @Published var unavailable: [String] = []
  @Published var selection: String?
  @Published var states: [String: String] = [:]
  @Published var editing: EditSession?
  @Published var notice: String?
  @Published var busy = false
  @Published var agent: String?
  @Published var loaded = false
  private var refreshing = false
  let service = Bridge()

  var selected: Machine? { machines.first { $0.name == selection } }

  func refresh() async {
    guard !refreshing, !busy else { return }
    refreshing = true
    defer {
      refreshing = false
      loaded = true
    }
    do {
      let previous = states
      let (list, missing, status) = try await Task.detached { [service] in
        let (list, missing) = try service.inventory()
        var states: [String: String] = [:]
        for vm in list {
          do { states[vm.name] = try service.status(vm.name) } catch let e as BridgeError
            where e.code == "busy"
          { states[vm.name] = previous[vm.name] ?? "busy" } catch {
            states[vm.name] = "unavailable"
          }
        }
        return (list, missing, states)
      }.value
      machines = list
      unavailable = missing
      states = status
      if selected == nil { selection = list.first?.name }
      if let selected, states[selected.name] != "running" { agent = nil }
    } catch {
      if !loaded { notice = error.localizedDescription }
    }
  }

  func perform(_ action: @escaping (Bridge) throws -> Void, completion: @escaping () -> Void = {}) {
    guard !busy else { return }
    busy = true
    Task {
      do {
        try await Task.detached { [service] in try action(service) }.value
        completion()
      } catch { notice = error.localizedDescription }
      busy = false
      await refresh()
    }
  }

  func showWindows(_ name: String) {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        let pid = try await Task.detached { [service] in try service.windowPID(name) }.value
        guard let app = NSRunningApplication(processIdentifier: pid),
          app.executableURL?.lastPathComponent == "qemu-system-aarch64",
          app.activate(options: [.activateAllWindows])
        else {
          notice = "Не удалось открыть окно. Проверьте, не свёрнуто ли оно в Dock."
          return
        }
      } catch { notice = error.localizedDescription }
    }
  }

  func checkAgent(_ name: String) {
    agent = nil
    perform(
      { bridge in
        let info = try bridge.rpc(name, operation: "ping")
        guard info["interactive"] as? Bool == true else {
          throw BridgeError("inactive", "Войдите в Windows для запуска агента.")
        }
      }, completion: { if self.selection == name { self.agent = "На связи" } })
  }

  func save(_ item: EditSession) {
    perform(
      { bridge in
        if item.new { try bridge.create(item.machine) } else { try bridge.update(item.machine) }
      },
      completion: {
        self.editing = nil
        self.selection = item.machine.name
      })
  }
}
