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
                Text("Серия, которую вы смотрите, сохраняется на телефон целиком, пока идёт, а следующие по очереди скачиваются наперёд — в той же озвучке и качестве. Перемотка и пропуск опенинга мгновенные, видео не застывает на медленном сервере, следующая серия открывается сразу. Файлы лежат в отдельном кэше и не попадают в «Скачанное».")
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
                    Text("Серии качаются по одной, друг за другом. Серия в 1080p весит 0,5–1 ГБ. Текущая серия всегда в приоритете: когда плееру не хватает запаса, загрузка встаёт на паузу. Не качается в режиме энергосбережения, экономии трафика или когда на телефоне меньше 2 ГБ.")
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
                    Text("Просмотренная серия удаляется через сутки, неоткрытая — через неделю. Когда кэш заполнен, первыми удаляются самые старые.")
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
