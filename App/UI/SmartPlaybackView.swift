import SwiftUI

/// Settings → Умное воспроизведение: on/off, mobile data, how many
/// episodes ahead, the cache size, and what is in the cache now.
struct SmartPlaybackView: View {
    @AppStorage(SmartCache.Key.enabled) private var enabled = true
    @AppStorage(SmartCache.Key.cellular) private var cellular = true
    @AppStorage(SmartCache.Key.ahead) private var ahead = 2
    @AppStorage(SmartCache.Key.limitGB) private var limitGB = 5.0
    @State private var confirmClear = false
    @State private var frames = EpisodeThumbnails.usage()

    private var cache: SmartCache { SmartCache.shared }

    var body: some View {
        Form {
            Section {
                Toggle("Умное воспроизведение", isOn: $enabled)
            } footer: {
                Text("Серии качаются заранее, чтобы не ждать загрузки.")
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
                    Text("Серия в 1080p — 0,5–1 ГБ.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Размер кэша", value: "\(Int(limitGB)) ГБ")
                        Slider(value: $limitGB, in: 1...20, step: 1)
                    }
                    LabeledContent("Занято", value: ByteText.string(cache.usedBytes + frames.bytes))
                    framesRow
                    if let a = cache.active, let e = cache.entries[a.id] {
                        LabeledContent("Качается", value: "Серия \(e.episodeNumber) · \(Int(a.fraction * 100))%")
                    } else if let why = cache.pauseReason {
                        LabeledContent("Ждёт", value: why)
                    }
                    clearButton
                } header: {
                    Text("Кэш")
                } footer: {
                    Text("Просмотренное удаляется через сутки, неоткрытое — через неделю.")
                }
            } else {
                Section {
                    framesRow
                    clearButton
                } header: {
                    Text("Кэш")
                } footer: {
                    Text("Не больше 150 МБ.")
                }

                if !cache.entries.isEmpty {
                    Section("В кэше") {
                        ForEach(cache.sortedEntries) { e in
                            CacheEntryRow(entry: e, fraction: nil)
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
        .onAppear { frames = EpisodeThumbnails.usage() }
        .confirmationDialog("Очистить кэш?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) {
                cache.clear()
                Task {
                    await EpisodeThumbnails.shared.clearAll()
                    frames = EpisodeThumbnails.usage()
                }
            }
        }
    }

    private var framesRow: some View {
        LabeledContent("Кадры серий", value: frames.count == 0 ? "нет"
            : "\(frames.count) · \(ByteText.string(frames.bytes))")
    }

    private var clearButton: some View {
        Button("Очистить кэш", role: .destructive) { confirmClear = true }
            .disabled(cache.entries.isEmpty && frames.count == 0)
    }
}

/// One episode in the cache: the title, episode, dub, quality, size, and
/// the download bar under the one coming now; in «Скачанное» with its
/// picture, as the saved ones. Swipe to remove it.
struct CacheEntryRow: View {
    let entry: SmartCache.Entry
    /// How much of it is here, while it downloads; nil keeps the bar away.
    let fraction: Double?
    /// A tap plays it (in «Скачанное»); nil leaves the row a plain line.
    var play: (() -> Void)? = nil

    var body: some View {
        if let play {
            Button(action: play) { content }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: 12) {
            if play != nil {
                EpisodeThumb(episodeId: entry.id, fallback: SmartCache.shared.anime(entry).cover)
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    .accessibilityElement()
                    .accessibilityIdentifier("cache.picture")
            }
            lines
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cache.\(entry.id)")
        .swipeActions {
            Button("Удалить", role: .destructive) { SmartCache.shared.remove(entry.id) }
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.animeTitle).font(.cardTitle).lineLimit(1)
            Text(detail).font(.meta).foregroundStyle(.secondary)
            if let fraction {
                ProgressView(value: fraction)
                    .tint(.accentColor)
                    .padding(.top, 4)
                    .accessibilityIdentifier("cache.progress")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var detail: String {
        let e = entry
        var parts = ["Серия \(e.episodeNumber)", e.team, "\(e.quality)p"]
        if let fraction {
            parts.append("качается \(Int(fraction * 100))%")
        } else if e.complete {
            parts.append(ByteText.string(e.size))
            if e.playedAt != nil { parts.append("открывали") }
        } else if e.size > 0 {
            parts.append("скачано \(Int(Double(e.received) / Double(e.size) * 100))%")
        }
        return parts.joined(separator: " · ")
    }
}
