import SwiftUI
import WinBridgeCore

struct LibraryView: View {
  @EnvironmentObject private var library: Library

  var body: some View {
    NavigationSplitView {
      List(selection: $library.selection) {
        Section("Машины") {
          ForEach(library.machines) { machine in
            Label {
              VStack(alignment: .leading, spacing: 3) {
                Text(machine.name).lineLimit(1)
                Status(state: library.states[machine.name])
              }.padding(.vertical, 5)
            } icon: {
              Image(systemName: "desktopcomputer").font(.title3)
            }.tag(machine.name)
          }
        }
        if !library.unavailable.isEmpty {
          Section("Проверьте конфигурацию") {
            ForEach(library.unavailable, id: \.self) { folder in
              Label(folder, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary).lineLimit(1)
                .help("Не удалось прочитать machine.json в папке " + folder)
                .selectionDisabled()
            }
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
      .safeAreaInset(edge: .bottom) {
        Button {
          library.editing = EditSession(new: true, machine: Machine.recommended(name: "Windows"))
        } label: {
          Label("Новая машина", systemImage: "plus.circle")
        }
        .buttonStyle(.plain).padding().frame(maxWidth: .infinity, alignment: .leading)
      }
    } detail: {
      if let machine = library.selected {
        MachineDetail(machine: machine, state: library.states[machine.name] ?? "busy")
          .id(machine.name)
      } else if library.loaded {
        ContentUnavailableView {
          Label("Первая машина", systemImage: "desktopcomputer")
        } description: {
          Text("Выберите ISO Windows 11 ARM64 и выделите ресурсы для гостевой системы.")
        } actions: {
          Button("Создать машину…") {
            library.editing = EditSession(new: true, machine: Machine.recommended(name: "Windows"))
          }
          .buttonStyle(.borderedProminent)
        }
      } else {
        ProgressView()
      }
    }
    .disabled(library.busy)
    .toolbar {
      ToolbarItem {
        if library.busy {
          ProgressView().controlSize(.small)
        } else {
          Button {
            Task { await library.refresh() }
          } label: {
            Label("Обновить", systemImage: "arrow.clockwise")
          }
        }
      }
    }
    .onChange(of: library.selection) { _, _ in library.agent = nil }
    .sheet(item: $library.editing) { draft in
      ConfigurationView(session: draft).environmentObject(library).alertNotice(library)
    }
    .alertNotice(library, main: true)
    .task {
      while !Task.isCancelled {
        await library.refresh()
        try? await Task.sleep(for: .seconds(4))
      }
    }
  }
}

extension View {
  func alertNotice(_ library: Library, main: Bool = false) -> some View {
    alert(
      "WinBridge",
      isPresented: Binding(
        get: { library.notice != nil && (!main || library.editing == nil) },
        set: { if !$0 { library.notice = nil } })
    ) {
      Button("Понятно") { library.notice = nil }
    } message: {
      Text(library.notice ?? "")
    }
  }
}

struct Status: View {
  let state: String?
  var label: String {
    switch state {
    case "running": return "Работает"
    case "stopped": return "Выключена"
    case "paused": return "Приостановлена"
    case "stopping": return "Завершает работу"
    case "unavailable": return "Нет ответа"
    default: return "Проверка…"
    }
  }
  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(
        state == "running" ? Color.green : state == "stopped" ? Color.secondary : Color.orange
      )
      .frame(width: 7, height: 7)
      Text(label).font(.caption).foregroundStyle(.secondary)
    }.accessibilityElement(children: .combine)
  }
}

struct MachineDetail: View {
  @EnvironmentObject private var library: Library
  let machine: Machine
  let state: String
  @State private var confirmPowerOff = false
  @State private var showingPath = false
  @State private var executable = ""

  private var memory: String {
    if machine.memoryMiB.isMultiple(of: 1024) { return "\(machine.memoryMiB / 1024) ГиБ" }
    return "\(machine.memoryMiB) МиБ"
  }

  private func launch(_ target: LaunchTarget) {
    library.perform { try $0.launch(machine.name, target: target) }
  }

  private func property(_ title: String, _ value: String, _ icon: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).frame(width: 20).foregroundStyle(Color.accentColor)
      Text(title).foregroundStyle(.secondary)
      Spacer(minLength: 12)
      Text(value).lineLimit(1).truncationMode(.middle).help(value)
    }
  }

  private func resource(_ title: String, _ value: String, _ symbol: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Label(title, systemImage: symbol).foregroundStyle(.secondary).font(.callout)
      Text(value).font(.title2.weight(.medium)).monospacedDigit()
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private var heading: some View {
    HStack(spacing: 16) {
      Image(systemName: "desktopcomputer")
        .font(.system(size: 33, weight: .medium))
        .foregroundStyle(.white)
        .frame(width: 70, height: 70)
        .background(
          LinearGradient(
            colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
          in: RoundedRectangle(cornerRadius: 17, style: .continuous))
      VStack(alignment: .leading, spacing: 4) {
        Text(machine.name).font(.largeTitle.weight(.semibold)).lineLimit(1).help(machine.name)
        HStack(spacing: 10) {
          Text("Windows 11 · ARM64").foregroundStyle(.secondary).font(.caption)
          Status(state: state)
        }
      }
      Spacer(minLength: 2)
      if state == "stopped" {
        Button {
          library.perform { try $0.start(machine.name, install: machine.installer != nil) }
        } label: {
          Label(
            machine.installer == nil ? "Запустить" : "Запустить с ISO", systemImage: "play.fill")
        }.buttonStyle(.borderedProminent).controlSize(.large)
      } else if state == "running" {
        HStack(spacing: 8) {
          Button {
            library.showWindows(machine.name)
          } label: {
            Label("Показать Windows", systemImage: "macwindow")
          }.buttonStyle(.borderedProminent)
          Button {
            library.perform { try $0.shutdown(machine.name) }
          } label: {
            Label("Завершить работу", systemImage: "power").labelStyle(.iconOnly)
          }.help("Завершить работу Windows")
        }.controlSize(.large)
      }
    }
  }

  private var options: some View {
    GroupBox {
      VStack(spacing: 13) {
        HStack(spacing: 18) {
          resource("Процессор", "\(machine.cpus) vCPU", "cpu")
          Divider()
          resource("Память", memory, "memorychip")
          Divider()
          resource("Диск", "\(machine.diskGiB) ГиБ", "internaldrive")
        }.fixedSize(horizontal: false, vertical: true)
        Divider()
        property("Графика", machine.graphics == .basic ? "Базовая" : "DirectX 11 · DXMT", "display")
        property("Сеть", machine.network ? "NAT" : "Отключена", "network")
      }.padding(12)
    }
  }

  private var media: some View {
    GroupBox {
      VStack(spacing: 12) {
        property(
          "Установочный ISO",
          machine.installer.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Не выбран",
          "opticaldisc")
        property(
          "Дополнительный CD",
          machine.tools.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Не подключён",
          "externaldrive")
        if state == "stopped" {
          Divider()
          HStack {
            Button("Настроить…") { library.editing = EditSession(new: false, machine: machine) }
            Spacer()
            if machine.installer != nil {
              Button("Запустить без ISO") {
                library.perform { try $0.start(machine.name) }
              }
            }
          }
        }
      }.padding(12)
    }
  }

  private var controls: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label("Агент Windows", systemImage: "terminal").font(.headline)
          if let agent = library.agent { Text(agent).foregroundStyle(.green).font(.caption) }
          Spacer()
          Button("Проверить связь") { library.checkAgent(machine.name) }
            .disabled(state != "running")
        }
        HStack(spacing: 8) {
          Text("winbridge ping \(machine.name)").font(.system(.callout, design: .monospaced))
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("winbridge ping \(machine.name)", forType: .string)
          } label: {
            Image(systemName: "doc.on.doc")
          }
          .buttonStyle(.plain).help("Скопировать команду")
          Spacer(minLength: 4)
          Menu("Запустить программу") {
            Button("ROBIN Studio") { launch(.studio) }
            Divider()
            Button("Блокнот") { launch(.executable(#"C:\Windows\System32\notepad.exe"#)) }
            Button("Проводник") { launch(.executable(#"C:\Windows\explorer.exe"#)) }
            Button("PowerShell") {
              launch(.executable(#"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#))
            }
            Divider()
            Button("По пути в Windows…") { showingPath = true }
          }.fixedSize().disabled(state != "running")
        }
        if state != "running" {
          Text("Команды станут доступны после входа в Windows с установленным агентом.").font(
            .caption
          ).foregroundStyle(.secondary)
        }
      }.padding(12)
    }
    .alert("Открыть программу в Windows", isPresented: $showingPath) {
      TextField(#"C:\Program Files\App\example.exe"#, text: $executable)
      Button("Открыть") { launch(.executable(executable)) }.disabled(executable.isEmpty)
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Введите полный путь к исполняемому файлу в виртуальной машине без аргументов.")
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        heading.padding(.bottom, 6)
        options
        media
        controls
        HStack {
          Button("Показать в Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([
              library.service.home.appendingPathComponent("VMs/\(machine.name)")
            ])
          }
          Spacer()
          if state == "running" || state == "paused" {
            Button("Остановить принудительно…", role: .destructive) { confirmPowerOff = true }
          }
        }.buttonStyle(.link)
      }.padding(26)
    }
    .confirmationDialog("Принудительно остановить \(machine.name)?", isPresented: $confirmPowerOff)
    {
      Button("Отключить питание", role: .destructive) {
        library.perform { try $0.forceStop(machine.name) }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Windows не успеет сохранить открытые документы. Возможна потеря данных.")
    }
  }
}
