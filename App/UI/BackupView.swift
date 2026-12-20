import SwiftUI
import UniformTypeIdentifiers

struct BackupView: View {
    private var manager: BackupManager { BackupManager.shared }

    @AppStorage(AutoBackup.signInKey) private var includeAuth = true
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
                Picker("Где хранить", selection: place) {
                    Text("Google Drive").tag(SharedFolder.Place.drive)
                    Text("iCloud").tag(SharedFolder.Place.cloud)
                    Text("Папка").tag(SharedFolder.Place.folder)
                }
                if manager.place == .drive {
                    driveRows
                } else {
                    LabeledContent("Папка", value: manager.folderName)
                }
                if manager.isShared, manager.place != .drive, let at = ProgressSync.shared.lastExchange {
                    LabeledContent("Синхронизировано", value: "в \(at.formatted(Date.FormatStyle(time: .shortened).locale(.ru)))")
                }
                if manager.place == .folder {
                    Button("Выбрать другую папку…") { pickingFolder = true }
                }
            } header: {
                Text("Общее для всех устройств")
            } footer: {
                Text(placeNote)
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
                Text("Резервные копии")
            } footer: {
                Text("Снимок всех данных на случай, если нужно вернуться назад. Создаётся при открытии приложения, если ничего не изменилось — пропускается. Ручные копии не удаляются.")
            }
            .onChange(of: autoBackup) { _, on in if on { manager.autoBackupIfDue() } }

            Section {
                Toggle("Включать вход в аккаунт", isOn: $includeAuth)
                Button {
                    Task { do {
                        let e = try await manager.createBackup(includeAuth: includeAuth)
                        message = "Создан бэкап: \(e.name)"
                    } catch {
                        message = "Не удалось создать бэкап: \(error.localizedDescription)"
                    } }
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
                Text("Нажмите на копию, чтобы восстановить из неё.")
            }
        }
        .tint(.accentColor)
        .tabBarRoom()
        .navigationTitle("Полная синхронизация")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarShown()
        .logsScreen("Резервные копии")
        .onAppear { manager.reload() }
        .refreshable { manager.reload() }
        // Each picker on a view of its own: two on one view, and only one opens.
        .background {
            Color.clear.folderPicker(isPresented: $pickingFolder) { res in
                switch res {
                case .success: message = "Выбрана папка: \(manager.folderName)"
                case .failure(let e): message = "Ошибка выбора папки: \(e.localizedDescription)"
                }
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { res in
            switch res {
            case .success(let url):
                Task { do {
                    try await manager.restore(from: url)
                    message = "Бэкап восстановлен."
                } catch {
                    message = "Не удалось восстановить: \(error.localizedDescription)"
                } }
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
                    Task { do {
                        try await manager.restore(from: t.url)
                        message = "Бэкап восстановлен."
                    } catch {
                        message = "Ошибка: \(error.localizedDescription)"
                    } }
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

    /// «Папка» is chosen once a folder is picked; the rest at once.
    private var place: Binding<SharedFolder.Place> {
        Binding(get: { manager.place }, set: { new in
            guard new != manager.place else { return }
            if new == .folder { pickingFolder = true } else { manager.use(new) }
        })
    }

    private static let shared = "Синхронизируются история, место просмотра, отметки серий, озвучки, найденные опенинги и эндинги, настройки и резервные копии. Скачанные серии и вход в аккаунт AnimeLib у каждого устройства свои."

    private var placeNote: String {
        switch manager.place {
        case .cloud:
            return manager.isShared
                ? Self.shared
                : "iCloud этой установке недоступен, копии остаются на устройстве."
                    + (GoogleClient.id == nil ? "" : " Чтобы всё было общим, выберите Google Drive.")
        case .drive where GoogleClient.id == nil:
            return "Вход через Google пока не подключён в этой версии AnimeLib. Всё остаётся на устройстве."
        case .drive where !GoogleAuth.shared.isConnected:
            return "Войдите в Google, и всё станет общим для ваших устройств. Пока входа нет, данные и копии остаются на этом устройстве. " + Self.shared
        case .drive:
            return Self.shared + " Войдите в один и тот же аккаунт на каждом устройстве. Всё лежит в скрытой папке приложения, других ваших файлов на Google Drive AnimeLib не видит."
        case .folder:
            return Self.shared + " Выберите одну и ту же папку на каждом устройстве."
        }
    }

    @ViewBuilder private var driveRows: some View {
        let google = GoogleAuth.shared
        if google.isConnected {
            LabeledContent("Google Drive", value: "Подключён")
            if let problem = DriveSync.shared.problem {
                Text(problem).font(.meta).foregroundStyle(.orange)
            } else if let at = DriveSync.shared.lastSync {
                LabeledContent("Синхронизировано", value: "в \(at.formatted(Date.FormatStyle(time: .shortened).locale(.ru)))")
            }
            Button("Выйти из Google Drive", role: .destructive) {
                Task {
                    await google.disconnect()
                    DriveSync.shared.forget()
                }
            }
        } else {
            Button {
                Task {
                    do {
                        guard try await google.connect() else { return }
                        DriveSync.shared.forget()
                        manager.use(.drive)
                    } catch {
                        message = "Не удалось войти: \(error.localizedDescription)"
                    }
                }
            } label: {
                Text(google.needsSignIn ? "Войти через Google снова" : "Войти через Google")
            }
            .disabled(google.isAuthorizing || GoogleClient.id == nil)
        }
    }
}

private extension View {
    /// The system's folder picker, opened at iCloud Drive where it can be;
    /// the picked folder becomes the shared one.
    func folderPicker(isPresented: Binding<Bool>, done: @escaping (Result<Void, Error>) -> Void) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder]) { res in
            Task {
                do {
                    try await BackupManager.shared.setFolder(res.get())
                    done(.success(()))
                } catch {
                    done(.failure(error))
                }
            }
        }
        .fileDialogDefaultDirectory(SharedFolder.iCloudDrive)
    }
}
