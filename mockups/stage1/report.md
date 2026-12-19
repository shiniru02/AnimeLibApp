# Этап 1. Тесты: отчёт

Ветка `stage1-tests` (от `main` 238d62f). В `main` ничего не слито, релизов и тегов нет.
Зелёный прогон: https://github.com/shiniru02/AnimeLibApp/actions/runs/50358238776
(18.12.2026, 21:14–21:37 МСК, iPhone 16 Pro, iOS 26.2, симулятор на Intel-сервере GitHub).

## Итог

- Всего 55 тестов: 50 юнит-тестов и 5 UI-тестов. 53 прошли, 2 упали ожидаемо (XCTExpectFailure), неожиданных падений 0.
- Баг «пропадают кнопки после отменённого свайпа» воспроизводится в обоих видах:
  - отменённый свайп назад от края: нет ни кнопки «назад», ни кнопки «⋯» (`cancel-swipe.png`);
  - отменённое оттягивание страницы вниз (zoom-закрытие): то же самое (`cancel-zoom.png`).
  - Для сравнения `mini-normal.png`: страница тайтла после сворачивания плеера, без отменённого жеста, обе кнопки на месте.
  Эти две проверки помечены как ожидаемый сбой («чинится в этапе 2»). Когда этап 2 починит, тесты сами покажут, что кнопки вернулись (ожидание нестрогое, сбоя не будет).

## Список тестов

Юнит (`Tests/Unit`, 8 классов, 50 тестов):
- TimecodeTests (7): разбор и показ таймкодов, текст сайта туда и обратно.
- WatchRuleTests (7): правило «серия просмотрена» (за полминуты до эндинга, последние 90 с, короткие серии).
- JSONTests (8): разбор каталога из `Resources/catalog.json`, поиск тайтлов, пустой и битый ответ.
- TranslationQualityTests (6): выбор качества по лимиту, сортировка, пустой список.
- KodikSkipParseTests (6): разбор кнопок пропуска опенинга/эндинга у Kodik.
- ListFoldersTests (5): встроенные списки и статусы Kiku.
- ShikimoriIdTests (5): id Шикимори из ссылок.
- BackupCodingTests (6): резервная копия настроек туда и обратно.

UI (`Tests/UI`, 5 тестов, на сохранённых ответах, приложение запускается с `-UITestFixtures`):
- testOpenTitleAndBack: открыть тайтл из ленты и вернуться кнопкой «назад».
- testCancelledBackSwipeKeepsButtons: отменённый свайп назад (ожидаемый сбой, баг есть).
- testCancelledZoomDismissKeepsButtons: отменённое оттягивание вниз (ожидаемый сбой, баг есть).
- testOpenEpisodeShowsPlayer: открыть серию, показывается плеер.
- testCollapseToMiniAndBack: свернуть плеер свайпом в мини-окно и развернуть обратно.

## Вывод xcodebuild test (зелёный прогон, сокращённо)

```
Test Suite 'BackupCodingTests' passed at 2026-12-18 18:30:59.271.
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.056 (0.066) seconds
Test Suite 'JSONTests' passed at 2026-12-18 18:30:59.362.
	 Executed 8 tests, with 0 failures (0 unexpected) in 0.043 (0.090) seconds
Test Suite 'KodikSkipParseTests' passed at 2026-12-18 18:30:59.391.
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.018 (0.029) seconds
Test Suite 'ListFoldersTests' passed at 2026-12-18 18:30:59.426.
	 Executed 5 tests, with 0 failures (0 unexpected) in 0.012 (0.034) seconds
Test Suite 'ShikimoriIdTests' passed at 2026-12-18 18:30:59.626.
	 Executed 5 tests, with 0 failures (0 unexpected) in 0.011 (0.197) seconds
Test Suite 'TimecodeTests' passed at 2026-12-18 18:30:59.877.
	 Executed 7 tests, with 0 failures (0 unexpected) in 0.244 (0.251) seconds
Test Suite 'TranslationQualityTests' passed at 2026-12-18 18:30:59.906.
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.019 (0.028) seconds
Test Suite 'WatchRuleTests' passed at 2026-12-18 18:31:00.139.
	 Executed 7 tests, with 0 failures (0 unexpected) in 0.020 (0.232) seconds
Test Suite 'AnimeLibTests.xctest' passed at 2026-12-18 18:31:00.139.
	 Executed 50 tests, with 0 failures (0 unexpected) in 0.423 (0.936) seconds
Test Suite 'All tests' passed at 2026-12-18 18:31:00.140.

Test Suite 'All tests' started at 2026-12-18 18:31:20.606.
Test Suite 'AnimeLibUITests.xctest' started at 2026-12-18 18:31:20.608.
Test Suite 'AnimeLibUITests' started at 2026-12-18 18:31:20.612.
STAGE1 back swipe: back exists=false hittable=false; menu exists=false hittable=false; bug reproduced=true
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledBackSwipeKeepsButtons]' passed (54.178 seconds).
STAGE1 zoom dismiss: back exists=false hittable=false; menu exists=false hittable=false; bug reproduced=true
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledZoomDismissKeepsButtons]' passed (38.395 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testCollapseToMiniAndBack]' passed (49.947 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenEpisodeShowsPlayer]' passed (38.106 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenTitleAndBack]' passed (31.486 seconds).
Test Suite 'AnimeLibUITests' passed at 2026-12-18 18:34:52.735.
	 Executed 5 tests, with 0 failures (0 unexpected) in 212.113 (212.124) seconds
Test Suite 'AnimeLibUITests.xctest' passed at 2026-12-18 18:34:52.737.
	 Executed 5 tests, with 0 failures (0 unexpected) in 212.113 (212.129) seconds
Test Suite 'All tests' passed at 2026-12-18 18:34:52.739.
	 Executed 5 tests, with 0 failures (0 unexpected) in 212.113 (212.133) seconds
** TEST EXECUTE SUCCEEDED **
```
Сводка xcresult: passedTests 53, failedTests 0, expectedFailures 2, totalTestCount 55, result Passed.
Полные логи сборки и тестов каждого прогона лежат в ветке `stage1-ci-results`, папка `runs/<номер прогона>/`.

## Что падало по дороге и почему

1. Прогон 50348352729: отдельная задача пыталась скачать фикстуры с API сайта, сайт ответил серверу GitHub 403. Эту задачу убрал.
2. Прогон 50349330524: «All jobs were cancelled». GitHub 15 минут не нашёл свободный Mac на Apple Silicon (arm64) и сам отменил задачу, это его ограничение по мощностям. Отсюда письма «Tests: All jobs were cancelled». Перевёл тесты на Intel-сервер `macos-15-intel`, после этого задачи стартуют сразу.
3. Прогон 50352208048: всё собралось, 50 юнит-тестов прошли, баг воспроизвёлся. Два UI-теста были написаны неверно:
   - оттягивание на четверть экрана на самом деле закрывает страницу, это не «отменённый» жест. Теперь тянется на 10% экрана с паузой;
   - экран плеера остаётся в дереве и в свёрнутом виде (в нём живёт мини-окно), поэтому проверка «большой плеер исчез» была неверной. Теперь состояние определяется по размеру мини-окна.
   Ошибок в приложении эти два падения не показали.
4. Прогон 50358238776: зелёный.

Установка XcodeGen через brew на Intel-сервере шла 18 минут. Теперь берётся готовая сборка с релизов XcodeGen (с запасным путём через brew), прогон занимает около 23 минут.

## Фикстуры

- Настоящие ответы API взять не удалось: облачная машина до сайта не достаёт, а серверам GitHub сайт отвечает 403. Поэтому все ответы в `App/Fixtures` собраны вручную по форме кода приложения: 6 вымышленных тайтлов «(тест)», серии, плеер, подборки, константы. Картинки и видео на адресах `*.example.invalid`, поэтому обложки серые, видео чёрное.
- `Tests/Unit/Resources/kodik-page.html` тоже искусственный: в нём только строка с кнопками пропуска.
- На Маке можно заменить их настоящими: `python3 Tests/tools/fetch-fixtures.py` (только чтение, без входа в аккаунт). После этого стоит прогнать тесты ещё раз: часть проверок опирается на вымышленные id.
- Чего нет в фикстурах, приложение получает как 404: например, комментарии (на экране плеера видно «not found (HTTP 404)»). На сайт в режиме тестов не уходит ни один запрос, поэтому никакие отметки на сайте и в Kiku не меняются.

## Что изменено в приложении

- `App/Core/API.swift` (+20 строк, только в Debug): при `-UITestFixtures` ответы берутся из `App/Fixtures`, сеть не трогается.
- `project.yml`: цели AnimeLibTests и AnimeLibUITests, тесты в схеме. Дополнительно (чуть шире плана): в Release файлы `api_*.json` исключены из сборки (`EXCLUDED_SOURCE_FILE_NAMES`). Release в облаке не собирался, это стоит проверить на Маке при следующей сборке релиза.
- Метки `accessibilityIdentifier` (по 1–2 строки, логика не менялась):
  - `App/UI/AppTabBar.swift`: `tab.catalog`, `tab.<вкладка>` (2 строки)
  - `App/UI/MiniPlayer.swift`: `player.mini` (1 строка)
  - `App/UI/PlayerScreen.swift`: `player.screen` и `.accessibilityElement(children: .contain)` (2 строки)
  - `App/UI/Components.swift`: `anime.cell` (1 строка)
  - `App/UI/AnimeDetailView.swift`: `title.menu`, `episode.row` (2 строки)
- Новый workflow `.github/workflows/tests.yml` (только для ветки `stage1-tests` и ручного запуска). `build.yml` и `sources.yml` не тронуты.

## Риски слияния с этапом 0

Этап 0 на Маке правит нижнюю панель, скорость в плеере, настройки и загрузки. Пересечения:
- `AppTabBar.swift`: две строки с метками вкладок. Самый вероятный конфликт, решается вручную за минуту: метки дописать к новой версии кнопок.
- `MiniPlayer.swift`, `PlayerScreen.swift`: по 1–2 строки в конце `body`/`MiniControls`. Конфликт возможен, если этап 0 правил те же места.
- `Components.swift`: одна строка; этот файл трогает и этап 2.
- `AnimeDetailView.swift`: две строки.
После слияния нужно один раз прогнать тесты (вкладка Actions → Tests → Run workflow или `xcodebuild test` на Маке). Если этап 0 переименует вкладки, тест `testOpenTitleAndBack` проверяет `tab.feed`.

Проверка на доступность: мини-окно плеера видно для UI-тестов, хотя весь экран плеера помечен `accessibilityHidden` в свёрнутом виде. Отдельно с VoiceOver это не проверялось.
