import SwiftUI

/// Asks once for the shared folder when the app first opens, and once more a
/// week after «Позже». After that it is only in the settings.
enum FolderOffer {
    static let countKey = "folderOfferCount"
    /// The way through the system's picker: an iPad shows iCloud Drive at
    /// once, an iPhone under «Обзор».
    @MainActor static var path: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iCloud Drive → Открыть" : "Обзор → iCloud Drive → Открыть"
    }
    static let lastKey = "folderOfferLast"

    static func isDue(chosen: Bool, count: Int, last: Date?, now: Date = Date()) -> Bool {
        guard !chosen else { return false }
        if count == 0 { return true }
        return count == 1 && now.timeIntervalSince(last ?? .distantPast) > 7 * 86_400
    }

    @MainActor static var isDue: Bool {
        guard !ProcessInfo.processInfo.arguments.contains("-UITestFixtures") else { return false }
        let d = UserDefaults.standard
        return isDue(chosen: SharedFolder.isChosen, count: d.integer(forKey: countKey),
                     last: d.object(forKey: lastKey) as? Date)
    }

    static func noteShown() {
        let d = UserDefaults.standard
        d.set(d.integer(forKey: countKey) + 1, forKey: countKey)
        d.set(Date(), forKey: lastKey)
    }
}

struct FolderOfferHost: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard FolderOffer.isDue else { return }
                FolderOffer.noteShown()
                shown = true
            }
            .sheet(isPresented: $shown) { FolderOfferView() }
    }
}

struct FolderOfferView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Image(systemName: "icloud")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)
            Text("Продолжайте на любом устройстве")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text("Выберите iCloud Drive: приложение создаст там папку AnimeLib. В ней будут резервные копии и место, где вы остановились.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(FolderOffer.path)
                .font(.cardTitle)
                .multilineTextAlignment(.center)
            if let problem {
                Text(problem)
                    .font(.meta)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            Button("Выбрать папку") { picking = true }
                .buttonStyle(PrimaryButtonStyle())
            Button("Позже") { dismiss() }
                .font(.chip)
                .frame(minHeight: 38)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .frame(maxWidth: 480)
        .presentationDetents([.medium, .large])
        .folderPicker(isPresented: $picking) { result in
            switch result {
            case .success: dismiss()
            case .failure(let e): problem = "Папка не подошла: \(e.localizedDescription)"
            }
        }
    }
}

extension View {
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
