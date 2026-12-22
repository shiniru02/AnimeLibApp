# SkipBench

Стенд для проверки поиска пропусков вне приложения (macOS, консоль).
Использует настоящие файлы приложения: `App/Core/SkipDetector.swift`, `Mp4Audio.swift`,
`OpenSkips.swift` (с открытыми для стенда функциями AniSkip / Anime-Skip / Kodik),
`KodikStream.swift`, `Models.swift`, `JSON.swift`. Остальное приложение заменено заглушками (`Sources/Stubs.swift`).

    ./build.sh
    ./run.sh --first 1150 --count 20          # серии 1150–1169, соседи 1149 и 1170
    ./run.sh --first 1150 --count 20 --cold   # способ 1 без памяти о прошлых сериях
    ./run.sh --probe 1151                     # отладка: сходство каждой секунды с соседними сериями

Своя папка «дом» (`work/home`), данные приложения на Mac не трогаются. Итог: `results/skipbench.md`.
