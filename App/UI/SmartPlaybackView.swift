import SwiftUI

/// Settings → Умное воспроизведение: on/off, mobile data, how many
/// episodes ahead, the cache size, and what is in the cache now.
struct SmartPlaybackView: View {
    @AppStorage(SmartCache.Key.enabled) private var enabled = true
    @AppStorage(SmartCache.Key.cellular) private var cellular = true
    @AppStorage(SmartCache.Key.ahead) private var ahead = 2
    @AppStorage(SmartCache.Key.limitGB) private var limitGB = 5.0
    @State private var confirmClear = false

    private var cache: SmartCache { SmartCache.shared }

    var body: some View {
        Form {
            Section {
                Toggle("Умное воспроизведение", isOn: $enabled)
            } footer: {
                Text("Текущая серия сохраняется на телефон по ходу просмотра, следующие качаются заранее. Перемотка и переход к новой серии — без ожидания. В «Скачанное» не попадают.")
            }

            if enabled {
                Section {
                    Toggle("Через мобильный интернет", isOn: $cellular)
                    Stepper(value: $ahead, in: 1...5) {
                        LabeledContent("Серий наперёд", value: "\(ahead)")
                    }
                } header: {
                    Text("Загрузка")
                } footer: {
                    Text("По одной серии, 0,5–1 ГБ в 1080p. Встаёт на паузу, если плееру не хватает скорости, в энергосбережении и когда свободно меньше 2 ГБ.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Размер кэша", value: "\(Int(limitGB)) ГБ")
                        Slider(value: $limitGB, in: 1...20, step: 1)
                    }
                    LabeledContent("Занято", value: ByteText.string(cache.usedBytes))
                    if let a = cache.active, let e = cache.entries[a.id] {
                        LabeledContent("Качается", value: "Серия \(e.episodeNumber) · \(Int(a.fraction * 100))%")
                    } else if let why = cache.pauseReason {
                        LabeledContent("Ждёт", value: why)
                    }
                    Button("Очистить кэш", role: .destructive) { confirmClear = true }
                        .disabled(cache.entries.isEmpty)
                } header: {
                    Text("Кэш")
                } footer: {
                    Text("Просмотренные удаляются через сутки, неоткрытые — через неделю, при нехватке места — самые старые.")
                }

                if !cache.entries.isEmpty {
                    Section("В кэше") {
                        ForEach(cache.sortedEntries) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.animeTitle).font(.cardTitle).lineLimit(1)
                                Text(detail(e)).font(.meta).foregroundStyle(.secondary)
                            }
                            .swipeActions {
                                Button("Удалить", role: .destructive) { cache.remove(e.id) }
                            }
                        }
                    }
                }
            }
        }
        .tint(.accentColor)
        .tabBarRoom()
        .navigationTitle("Умное воспроизведение")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: enabled) { _, on in
            if !on { cache.stopAll() }
        }
        .onChange(of: limitGB) { _, _ in cache.applyLimit() }
        .confirmationDialog("Удалить все серии из кэша?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { cache.clear() }
        }
    }

    private func detail(_ e: SmartCache.Entry) -> String {
        var parts = ["Серия \(e.episodeNumber)", e.team, "\(e.quality)p"]
        if e.complete {
            parts.append(ByteText.string(e.size))
            if e.playedAt != nil { parts.append("открывали") }
        } else if e.size > 0 {
            parts.append("скачано \(Int(Double(e.received) / Double(e.size) * 100))%")
        }
        return parts.joined(separator: " · ")
    }
}
