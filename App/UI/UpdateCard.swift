import SwiftUI

extension AppUpdate {
    /// The file comes, then «Поделиться» opens from `frame`; what went wrong
    /// comes back in words.
    func downloadAndShare(from frame: CGRect) async -> String? {
        do {
            ShareSheet.open(try await download(), from: frame)
            return nil
        } catch {
            log("Обновление не скачалось: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }
}

extension View {
    /// A newer version, offered like a notification: over a tab's page, but
    /// under its title (and under the lists in the library).
    func updateOffered() -> some View {
        overlay(alignment: .top) { UpdateCard() }
    }
}

/// «AnimeLib 2.59 · Скачать», until it is installed or closed.
private struct UpdateCard: View {
    @State private var frame: CGRect = .zero
    @State private var problem: String?
    private var update: AppUpdate { AppUpdate.shared }

    var body: some View {
        VStack(spacing: 0) {
            if let release = update.offered {
                card(release)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: update.offered)
        .alert("Не скачалось", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("ОК", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func card(_ release: AppUpdate.Release) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return HStack(spacing: 12) {
            Image("UpdateIcon")
                .resizable()
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("AnimeLib \(release.version)").font(.cardTitle)
                Text(update.progress != nil ? "Скачивается…"
                    : release.size > 0 ? "\(release.beta ? "Бета-версия" : "Новая версия") · \(ByteText.string(Int64(release.size)))"
                    : release.beta ? "Бета-версия" : "Новая версия")
                    .font(.meta)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if let progress = update.progress {
                Text("\(Int(progress * 100)) %")
                    .font(.chip)
                    .monospacedDigit()
            } else {
                Button("Скачать") {
                    Task { problem = await update.downloadAndShare(from: frame) }
                }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                .accessibilityIdentifier("update.download")
                Button { update.close() } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Скрыть обновление")
                .accessibilityIdentifier("update.close")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, update.progress == nil ? 8 : 18)
        .frame(height: 72)
        .overlay(alignment: .bottomLeading) {
            if let progress = update.progress {
                GeometryReader { g in
                    Color.accentColor.frame(width: g.size.width * progress)
                }
                .frame(height: 4)
                .background(Color.primary.opacity(0.14))
            }
        }
        .background(LinearGradient(colors: [Color.accentColor.opacity(0.34), Color.accentColor.opacity(0.14)],
                                   startPoint: .leading, endPoint: .trailing))
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1) }
        .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
        .frame(maxWidth: 560)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}
