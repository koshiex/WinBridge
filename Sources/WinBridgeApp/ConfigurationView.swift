import SwiftUI
import UniformTypeIdentifiers
import WinBridgeCore

struct ConfigurationView: View {
  @EnvironmentObject private var library: Library
  @Environment(\.dismiss) private var dismiss
  @State var session: EditSession

  var body: some View {
    VStack(spacing: 0) {
      Text(session.new ? "Новая виртуальная машина" : "Настройки машины")
        .font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(20)
      Form {
        Section {
          TextField("Имя", text: $session.machine.name).disabled(!session.new)
          Stepper(
            "\(session.machine.cpus) vCPU", value: $session.machine.cpus,
            in: 2...max(2, min(32, ProcessInfo.processInfo.activeProcessorCount)))
          Stepper(
            "Память · \(session.machine.memoryMiB) МиБ", value: $session.machine.memoryMiB,
            in:
              4096...max(
                4096, min(131072, Int(ProcessInfo.processInfo.physicalMemory >> 20) - 2048)),
            step: 1024)
          if session.new {
            Stepper(
              "Диск · \(session.machine.diskGiB) ГиБ", value: $session.machine.diskGiB,
              in: 64...4096, step: 4)
          }
          Toggle("Сетевая карта с NAT", isOn: $session.machine.network)
        } footer: {
          if session.new { Text("До 40 символов. Латинские буквы, цифры, дефис и подчёркивание.") }
        }
        Section {
          media("Windows 11 ARM64", path: $session.machine.installer)
          media("Драйверы и агент", path: $session.machine.tools)
        } footer: {
          Text(
            "Подключайте только доверенные образы. При установке Windows может автоматически запустить программы со второго носителя."
          )
        }
        Section {
          Picker("Графика", selection: $session.machine.graphics) {
            Text("Базовая").tag(Graphics.basic)
            Text("DXMT").tag(Graphics.dxmt)
          }.pickerStyle(.segmented)
        } footer: {
          Text(
            session.machine.graphics == .basic
              ? "Подходит для установки Windows и восстановления."
              : "DirectX 11 через Metal. До установки viogpu3d сохраните копию выключенной машины. Драйвер экспериментальный."
          )
        }
      }.formStyle(.grouped)
      HStack {
        Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if library.busy { ProgressView().controlSize(.small) }
        Button(session.new ? "Создать" : "Сохранить") { library.save(session) }
          .keyboardShortcut(.defaultAction)
          .disabled(session.machine.name.isEmpty || session.new && session.machine.installer == nil)
      }.padding(18)
    }.frame(width: 560, height: 656).disabled(library.busy)
  }

  private func media(_ name: String, path: Binding<String?>) -> some View {
    LabeledContent(name) {
      HStack {
        if let file = path.wrappedValue {
          Text(URL(fileURLWithPath: file).lastPathComponent).lineLimit(1).truncationMode(.middle)
            .help(file)
          Button {
            path.wrappedValue = nil
          } label: {
            Image(systemName: "xmark.circle.fill")
          }
          .buttonStyle(.borderless).help("Отключить")
        }
        Button("Выбрать…") {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [.init(filenameExtension: "iso") ?? .diskImage]
          panel.canChooseDirectories = false
          panel.allowsMultipleSelection = false
          if panel.runModal() == .OK { path.wrappedValue = panel.url?.path }
        }
      }
    }
  }
}
