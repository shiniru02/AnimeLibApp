import SwiftUI
import UniformTypeIdentifiers

/// Settings → Синхронизация → Сохранённые версии: to go back to one of them.
struct VersionsView: View {
    private var manager: BackupManager { BackupManager.shared }

    @AppStorage(AutoBackup.signInKey) private var includeAuth = true
    @State private var pickingFile = false
    @State private var restoreTarget: BackupManager.Entry?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Button("Сохранить сейчас") {
                    Task { do {
                        try await manager.createBackup(includeAuth: includeAuth)
                    } catch {
                        message = "Не сохранилось: \(error.localizedDescription)"
                    } }
                }
                Button("Открыть из файла…") { pickingFile = true }
                Toggle("Хранить вход в AnimeLib", isOn: $includeAuth)
            }

            Section {
                if manager.items.isEmpty {
                    Text("Пока нет").foregroundStyle(.secondary)
                }
                ForEach(manager.items, content: row)
            } footer: {
                if !manager.items.isEmpty { Text("Нажмите на версию, чтобы вернуться к ней.") }
            }
        }
        .tint(.accentColor)
        .tabBarRoom()
        .navigationTitle("Сохранённые версии")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarShown()
        .logsScreen("Сохранённые версии")
        .onAppear { manager.reload() }
        .refreshable { manager.reload() }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.json]) { res in
            switch res {
            case .success(let url): restore(url)
            case .failure(let err): message = err.localizedDescription
            }
        }
        .confirmationDialog(
            "Вернуться к версии \(restoreTarget.map { Self.date($0.date) } ?? "")?",
            isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Вернуться") {
                if let t = restoreTarget { restore(t.url) }
                restoreTarget = nil
            }
            Button("Отмена", role: .cancel) { restoreTarget = nil }
        } message: {
            Text(SharedFolder.syncs ? "Изменится на всех устройствах. Нынешнее состояние тоже сохранится."
                : "Нынешнее состояние тоже сохранится.")
        }
        .alert("Сохранённые версии", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("ОК", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ item: BackupManager.Entry) -> some View {
        HStack {
            Button {
                restoreTarget = item
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.date(item.date))
                        .font(.cardTitle)
                        .foregroundStyle(Color.primary)
                    Text("\(item.origin) · \(ByteText.string(item.size))")
                        .font(.meta)
                        .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
        }
        .swipeActions {
            Button("Удалить", role: .destructive) { manager.delete(item) }
        }
    }

    private func restore(_ url: URL) {
        Task { do {
            try await manager.restore(from: url)
            message = "Готово."
        } catch {
            message = "Не получилось: \(error.localizedDescription)"
        } }
    }

    private static func date(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(.ru))
    }
}
