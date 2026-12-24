import SwiftUI
import UniformTypeIdentifiers

/// Settings → Синхронизация: one switch, where it is kept, and the way to
/// the saved versions.
struct SyncView: View {
    private var manager: BackupManager { BackupManager.shared }

    @AppStorage(SharedFolder.enabledKey) private var syncs = true
    @State private var pickingFolder = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Синхронизация", isOn: $syncs)
                    .accessibilityIdentifier("sync.switch")
                if syncs {
                    Picker("Где хранить", selection: place) {
                        choice("Google Drive", "Копии не потеряются и есть на всех устройствах")
                            .tag(SharedFolder.Place.drive)
                        choice("Папка", "Копии лежат в «Файлах»")
                            .tag(SharedFolder.Place.folder)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if manager.place == .drive { driveRows } else { folderRows }
                }
            } footer: {
                Text(note)
            }
            .onChange(of: syncs) { _, on in
                log("Синхронизация: \(on ? "включена" : "выключена")")
                if on { manager.syncTurnedOn() }
            }

            Section {
                NavigationLink(value: SettingsRoute.versions) {
                    LabeledContent("Сохранённые версии", value: "\(manager.items.count)")
                }
            } footer: {
                Text(syncs ? "Сохраняются раз в день, чтобы можно было вернуться назад." : "Новые сами не сохраняются.")
            }
        }
        .tint(.accentColor)
        .tabBarRoom()
        .navigationTitle("Синхронизация")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarShown()
        .logsScreen("Синхронизация")
        .onAppear { manager.reload() }
        .refreshable { await ProgressSync.shared.pull(within: 10) }
        .folderPicker(isPresented: $pickingFolder) { res in
            if case .failure(let e) = res { message = "Ошибка выбора папки: \(e.localizedDescription)" }
        }
        .alert("Синхронизация", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("ОК", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    /// «Папка» is the app's own folder until another is picked. (iCloud was a
    /// choice of its own, but a copy signed by anyone else has none: the
    /// copies stayed on the device under its name.)
    private var place: Binding<SharedFolder.Place> {
        Binding(get: { manager.place == .drive ? .drive : .folder }, set: { new in
            guard new != (manager.place == .drive ? .drive : .folder) else { return }
            if new == .drive { manager.use(.drive) } else { manager.useFolder() }
        })
    }

    private func choice(_ title: String, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(about).font(.meta).foregroundStyle(.secondary)
        }
    }

    private var note: String {
        guard syncs else { return "Это устройство ничего не отправляет и не получает." }
        let same = "История, отметки, озвучки и настройки одинаковы на всех устройствах"
        switch manager.place {
        case .cloud:
            return manager.isShared ? same + "." : "Всё остаётся только на этом устройстве."
        case .drive where GoogleClient.id == nil:
            return "Вход через Google недоступен, всё остаётся на этом устройстве."
        case .drive where !GoogleAuth.shared.isConnected:
            return "Войдите на всех устройствах в один аккаунт Google: история, озвучки и настройки станут общими."
        case .drive:
            return same + " с этим аккаунтом Google."
        case .folder:
            return same + " с этой папкой."
        }
    }

    @ViewBuilder private var folderRows: some View {
        LabeledContent("Где", value: manager.folderName)
        if manager.isShared { done(ProgressSync.shared.lastExchange) }
        Button("Выбрать другую папку…") { pickingFolder = true }
        if manager.place == .folder {
            Button("Вернуть в папку приложения") { manager.use(.cloud) }
        }
    }

    @ViewBuilder private func done(_ at: Date?) -> some View {
        if let at {
            LabeledContent("Синхронизировано", value: "в \(at.formatted(Date.FormatStyle(time: .shortened).locale(.ru)))")
        }
    }

    @ViewBuilder private var driveRows: some View {
        let google = GoogleAuth.shared
        if google.isConnected {
            if let problem = DriveSync.shared.problem {
                Text(problem).font(.meta).foregroundStyle(.orange)
            } else {
                done(DriveSync.shared.lastSync)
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
