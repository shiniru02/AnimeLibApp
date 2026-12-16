import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    private var manager: BackupManager { BackupManager.shared }

    @State private var includeAuth = true
    @AppStorage(AutoBackup.enabledKey) private var autoBackup = true
    @AppStorage(AutoBackup.periodKey) private var autoDays = 1
    @AppStorage(AutoBackup.keepKey) private var autoKeep = 10
    @State private var pickingFolder = false
    @State private var pickingFile = false
    @State private var restoreTarget: BackupManager.Entry?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Папка", value: manager.folderName)
                Button("Выбрать общую папку…") { pickingFolder = true }
                if manager.isCustomFolder {
                    Button("Сбросить на папку приложения", role: .destructive) {
                        manager.resetFolder()
                    }
                }
            } header: {
                Text("Папка бэкапов")
            } footer: {
                Text("Выберите общую папку в «Файлах» или iCloud Drive — тогда разные сборки приложения смогут сохранять и читать бэкапы из одного места.")
            }

            Section {
                Toggle("Автоматически", isOn: $autoBackup)
                if autoBackup {
                    Picker("Как часто", selection: $autoDays) {
                        Text("Раз в сутки").tag(1)
                        Text("Раз в неделю").tag(7)
                        Text("Раз в месяц").tag(30)
                    }
                    Stepper(value: $autoKeep, in: 1...30) {
                        LabeledContent("Хранить копий", value: "\(autoKeep)")
                    }
                    .onChange(of: autoKeep) { _, _ in manager.pruneAuto() }
                }
            } header: {
                Text("Автоматические копии")
            } footer: {
                Text("Копия делается сама, когда открываете приложение и подошёл срок. Если с прошлой копии ничего не изменилось, новая не создаётся. Лишние старые автоматические копии удаляются, созданные вручную остаются.")
            }
            .onChange(of: autoBackup) { _, on in if on { manager.autoBackupIfDue() } }

            Section {
                Toggle("Включать вход в аккаунт", isOn: $includeAuth)
                Button {
                    do {
                        let e = try manager.createBackup(includeAuth: includeAuth)
                        message = "Создан бэкап: \(e.name)"
                    } catch {
                        message = "Не удалось создать бэкап: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Создать бэкап сейчас", systemImage: "square.and.arrow.down.on.square")
                }
                Button {
                    pickingFile = true
                } label: {
                    Label("Восстановить из файла…", systemImage: "doc.badge.plus")
                }
            }

            Section {
                if manager.items.isEmpty {
                    Text("В папке пока нет бэкапов.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(manager.items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.cardTitle)
                                    .lineLimit(1)
                                Text("\(item.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(.ru))) · \(ByteText.string(item.size))")
                                    .font(.meta)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            ShareLink(item: item.url) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .buttonStyle(.borderless)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            restoreTarget = item
                        }
                        .swipeActions {
                            Button("Удалить", role: .destructive) {
                                manager.delete(item)
                            }
                        }
                    }
                }
            } header: {
                Text("Сохранённые бэкапы")
            } footer: {
                Text("Нажмите на любой бэкап, чтобы восстановить историю, прогресс, озвучки, настройки и вход.")
            }
        }
        .tint(.accentColor)
        .navigationTitle("Резервные копии")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear { manager.reload() }
        .refreshable { manager.reload() }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { res in
            switch res {
            case .success(let url):
                do {
                    try manager.setFolder(url)
                    message = "Выбрана папка: \(url.lastPathComponent)"
                } catch {
                    message = "Ошибка выбора папки: \(error.localizedDescription)"
                }
            case .failure(let err):
                message = err.localizedDescription
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { res in
            switch res {
            case .success(let url):
                do {
                    try manager.restore(from: url)
                    message = "Бэкап восстановлен."
                } catch {
                    message = "Не удалось восстановить: \(error.localizedDescription)"
                }
            case .failure(let err):
                message = err.localizedDescription
            }
        }
        .confirmationDialog(
            "Восстановить из «\(restoreTarget?.name ?? "")»?",
            isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Восстановить") {
                if let t = restoreTarget {
                    do {
                        try manager.restore(from: t.url)
                        message = "Бэкап восстановлен."
                    } catch {
                        message = "Ошибка: \(error.localizedDescription)"
                    }
                }
                restoreTarget = nil
            }
            Button("Отмена", role: .cancel) { restoreTarget = nil }
        } message: {
            Text("Текущая история, прогресс и настройки будут заменены данными из бэкапа.")
        }
        .alert("Резервная копия", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("ОК", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}
