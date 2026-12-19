# Этап 3: плеер разрезан на файлы

Коммит 72eab2b. Код только перенесён: построчная сверка до и после не нашла ни одной пропавшей или изменённой строки, кроме слов `private`. Добавились импорты и обёртки `extension PlayerModel`.

## Размеры
```
     432 App/UI/PlayerScreen.swift
     308 App/UI/PlayerPickers.swift
     191 App/UI/EpisodeStrip.swift
     486 App/UI/PlayerSeasons.swift
      64 App/UI/PlayerPieces.swift
      74 App/UI/EpisodePickerSheet.swift
     127 App/UI/KodikView.swift
     121 App/UI/PlayerModel+Episodes.swift
     461 App/UI/PlayerModel+Playback.swift
     390 App/UI/PlayerModel+Servers.swift
     162 App/UI/PlayerModel+Translations.swift
     141 App/UI/PlayerModel+Watched.swift
     359 App/UI/PlayerModel.swift
    3316 total
```

## Отличия от задания
- Добавлен `PlayerModel+Servers.swift`: раздел «Translations and quality» занимал 544 строки, больше предела в 500.
- Хранимое свойство `forceDirect` переехало к остальным свойствам класса: в extension его держать нельзя.
- В карту кода CLAUDE.md добавлены новые файлы, отдельным коммитом.

## Проверки
- Все тесты: 55 из 55.
- На симуляторе вручную: открыть серию, сменить озвучку и качество, скорость 1,5×, Kodik, следующая серия, свернуть в мини-плеер и развернуть. Запросов на запись на сайт не было.
- **Не проверено:** пропуск опенинга и само воспроизведение, из-за зависшего звука Мака время в плеере не идёт.
- В журнале есть зависания приложения на 8–15 секунд. Вероятная причина та же: плеер ждёт звук Мака. Такая остановка уже была найдена на этапе 1, до переноса.

## Где `private` снят
Только там, где иначе не собиралось (70 мест).

- `private(set)` (19): episode, translations, current, quality, kodikQualities, mode, subtitleText, skips, activeSkip, skipStatus, resumedAt, resumedFromSite, position, length, speed, notice, offlineItem, animeId, manualWatched
- `private`, свойства (35): kodikPosition, kodikLength, kodikWebOnly, cues, statusObservation, stallWatch, stallReopens, candidates, candidateIndex, networkRetries, warmedSpots, networkFailed, candidateStarted, pendingSeek, settledAt, openedAt, waitingFirstFrame, markedViewed, autoSkipped, loadToken, lastRecord, lastSave, notBegunAt, autoplay, seeking, seekTarget, heldAim, seekGeneration, jumpTask, seekBufferTask, lastTickTime, rewatching, forceDirect, isRewatch, endingStart
- `private`, функции (16): play, adopt, activateAudio, startCandidate, bufferState, watchStall, afterStart, resetSeekState, setActiveSkip, warmSkipTargets, findSkips, tick, record, saveSpot, setSubtitle, didEnd

## Дополнение 19.12.2026, после перезагрузки Мака
Проверено то, что раньше не удалось: видео играет и продолжается с сохранённого места (Kodik и AnimeLib), перемотка работает, опенинг пропускается сам (3:50 → 4:28 за 0,2 с). Зависаний в журнале нет: прежние остановки на 8–15 секунд были из-за звука Мака.
