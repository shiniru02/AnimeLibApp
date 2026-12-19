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
    @AppStorage(GoogleClient.pastedKey) private var clientID = ""

    var body: some View {
        Form {
            Section {
                Picker("Место", selection: place) {
                    Text("iCloud").tag(SharedFolder.Place.cloud)
                    Text("Google Drive").tag(SharedFolder.Place.drive)
                    Text("Папка").tag(SharedFolder.Place.folder)
                }
                if manager.place == .drive {
                    driveRows
                } else {
                    LabeledContent("Папка", value: manager.folderName)
                }
                if manager.isShared, manager.place != .drive, let at = ProgressSync.shared.lastExchange {
                    LabeledContent("Место просмотра", value: "обновлено в \(at.formatted(Date.FormatStyle(time: .shortened).locale(.ru)))")
                }
                if manager.place == .folder {
                    Button("Выбрать другую папку…") { pickingFolder = true }
                }
            } header: {
                Text("Где хранить")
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
                Text("Автоматические копии")
            } footer: {
                Text("Создаётся при открытии приложения, если ничего не изменилось — пропускается. Ручные копии не удаляются.")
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
        .navigationTitle("Резервные копии")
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

    private var placeNote: String {
        switch manager.place {
        case .cloud:
            return manager.isShared
                ? "Копии и место, где вы остановились, общие для всех ваших устройств."
                : "iCloud этой установке недоступен, копии остаются на устройстве. Чтобы место просмотра было общим, выберите Google Drive."
        case .drive:
            return "Место, где вы остановились, и копии хранятся в скрытой папке приложения на вашем Google Drive. Других ваших файлов AnimeLib не видит. Войдите в один и тот же аккаунт на каждом устройстве, дальше всё обновляется само."
        case .folder:
            return "Выберите одну и ту же папку на каждом устройстве: копии и место, где вы остановились, станут общими."
        }
    }

    @ViewBuilder private var driveRows: some View {
        let google = GoogleAuth.shared
        if google.isConnected {
            LabeledContent("Google Drive", value: "Подключён")
            if let problem = DriveSync.shared.problem {
                Text(problem).font(.meta).foregroundStyle(.orange)
            } else if let at = DriveSync.shared.lastSync {
                LabeledContent("Место просмотра", value: "обновлено в \(at.formatted(Date.FormatStyle(time: .shortened).locale(.ru)))")
            }
            Button("Выйти из Google Drive", role: .destructive) {
                Task {
                    await google.disconnect()
                    DriveSync.shared.forget()
                }
            }
        } else {
            if GoogleClient.builtIn == nil {
                TextField("Client ID из Google Cloud", text: $clientID)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
            }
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
                Text(google.needsSignIn ? "Войти в Google снова" : "Войти в Google")
            }
            .disabled(google.isAuthorizing || (GoogleClient.builtIn ?? GoogleClient.valid(clientID)) == nil)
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
