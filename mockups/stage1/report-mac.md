# Этап 1 на Маке: отчёт

Ветка `stage1-tests`, 19.12.2026. В `main` ничего не слито, релиза нет, код приложения на Маке не менялся. Этап 2 не начат.

Симулятор: отдельный чистый iPhone 18 Pro, iOS 27.3, без входа в аккаунт.

## Итог прогонов

| Прогон | Всего | Прошли | Ожидаемый сбой | Упали |
|---|---|---|---|---|
| 1. Прежние данные, собранные вручную | 55 | 53 | 2 | 0 |
| 2. Настоящие данные с настоящими адресами видео | 55 | 51 | 2 | 2 |
| 3. Настоящие данные, адреса видео ведут в никуда (итоговый, он в ветке) | 55 | 53 | 2 | 0 |

Ожидаемый сбой: баг с кнопками после отменённого свайпа. Он воспроизвёлся в обоих видах во всех трёх прогонах: нет ни «назад», ни «⋯».

## Почему упал прогон 2

Упали `testOpenEpisodeShowsPlayer` и `testCollapseToMiniAndBack`: после нажатия на серию приложение не отвечало больше трёх минут. В снимке потоков главный поток стоит в `PlayerModel.activate()` → `VideoWarmup.buffered` → `AVPlayerItem.currentTime` и ждёт блокировку AVFoundation. Другие потоки в это время стоят в запуске звука CoreAudio. Звук на Маке не работал и сам по себе: системный `afplay` тоже зависал (выход «Ableton out», настройки не менялись).

Поэтому адреса видео в сохранённых ответах заменены на `*.example.invalid`, как и было в данных из облака. Тесты проверяют экраны, а не сеть и звук Мака. **Воспроизведение настоящего видео этими тестами не проверяется.**

Замечено, не исправлялось: если система долго не отвечает плееру, зависает всё приложение, потому что запрос идёт из главного потока. На телефоне такое не проверялось.

## Что поменялось в данных

- `App/Fixtures`: 23 файла с ответами сайта вместо вымышленных. 6 тайтлов: Ван-Пис, Изгнанный реинкарнированный тяжёлый рыцарь, Чёрный клевер 2, Противостояние святого, Свадьба светлячков, Токийские мстители.
- `Tests/Unit/Resources`: настоящий каталог и скрипты настоящей страницы Kodik с отметками 00:00–01:51 и 22:53–24:37.
- `JSONTests.testParseCatalog` и `KodikSkipParseTests.testSavedPage`: ожидаемые значения заменены на значения из новых данных. Если скачать данные заново, их, возможно, придётся поправить.
- Обложки в данных настоящие, приложение в тестах загружает их из сети.
- Ответы по сериям сохранены только для первых серий, остальное приложение получает как 404.

`Tests/tools/fetch-fixtures.py` теперь перед сохранением:
- убирает страну, из которой шёл запрос, ники, id и аватары пользователей сайта, подписи ссылок Kodik;
- пропускает тайтлы и подборки 18+;
- заменяет адреса видео;
- берёт страницу Kodik, в которой отметки есть (раньше подходила и пустая).

Сохранённые файлы проверены поиском: токенов, имени аккаунта и страны в них нет. Запросы скрипта только GET, без входа.

## Что ещё было

- `xcodegen` на Маке не установлен. Местный генератор проекта дополнен тестовыми целями, проект для `main` он создаёт прежний.
- Самый первый прогон не засчитан: генератор не включал `DEBUG`, поэтому приложение брало данные с живого сайта, а не из файлов. В журнале приложения запросов на запись к сайту нет, входа в аккаунт не было.
- Релизная сборка для iPhone собирается, тестовых данных и тестового режима в ней нет.
- Слияние `main` в `stage1-tests` прошло без конфликтов.

## Коммиты в `stage1-tests`

- `c8574df` Tests: real site answers instead of the made-up ones
- `7198037` Merge branch 'main' into stage1-tests

## Итог xcodebuild test, прогон 3

```
Test Case '-[AnimeLibTests.BackupCodingTests testBrokenValueFailsTheDecode]' passed (0.003 seconds).
Test Case '-[AnimeLibTests.BackupCodingTests testFromUserDefaults]' passed (0.004 seconds).
Test Case '-[AnimeLibTests.BackupCodingTests testOtherTypesAreLeftOut]' passed (0.002 seconds).
Test Case '-[AnimeLibTests.BackupCodingTests testRoundTrip]' passed (0.002 seconds).
Test Case '-[AnimeLibTests.BackupCodingTests testWholeDoubleComesBackAsTheSameNumber]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.BackupCodingTests testWrapsWhatSettingsHold]' passed (0.001 seconds).
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.011 (0.013) seconds
Test Case '-[AnimeLibTests.JSONTests testBooleansAreNotNumbers]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.JSONTests testDataUnwrap]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.JSONTests testFindAnimeInCatalog]' passed (0.003 seconds).
Test Case '-[AnimeLibTests.JSONTests testFindAnimeLimit]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.JSONTests testFindAnimeSkipsRootAndRepeats]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.JSONTests testParseCatalog]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.JSONTests testParseEmptyAndBroken]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.JSONTests testTypesReadLoosely]' passed (0.001 seconds).
	 Executed 8 tests, with 0 failures (0 unexpected) in 0.008 (0.010) seconds
Test Case '-[AnimeLibTests.KodikSkipParseTests testCloseMarksJoin]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.KodikSkipParseTests testEndingByPlaceInTheEpisode]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.KodikSkipParseTests testHoursAndPlainSeconds]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.KodikSkipParseTests testNoMarks]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.KodikSkipParseTests testSavedPage]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.KodikSkipParseTests testTooShortAndBrokenPartsAreSkipped]' passed (0.000 seconds).
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.003 (0.004) seconds
Test Case '-[AnimeLibTests.ListFoldersTests testAllSumsTheCounts]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.ListFoldersTests testBuiltInLists]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ListFoldersTests testKikuStatusBySiteName]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ListFoldersTests testKikuStatusIgnoresCase]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ListFoldersTests testOwnListsHaveNoKikuStatus]' passed (0.000 seconds).
	 Executed 5 tests, with 0 failures (0 unexpected) in 0.002 (0.003) seconds
Test Case '-[AnimeLibTests.ShikimoriIdTests testDetailsReadIt]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.ShikimoriIdTests testDigitsInTheHostDoNotCount]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ShikimoriIdTests testFromLinks]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ShikimoriIdTests testNothing]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.ShikimoriIdTests testOtherShapes]' passed (0.000 seconds).
	 Executed 5 tests, with 0 failures (0 unexpected) in 0.002 (0.003) seconds
Test Case '-[AnimeLibTests.TimecodeTests testDisplay]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testDisplayNeverBreaks]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testSecondsFromNothing]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testSecondsFromSiteText]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testSiteText]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testSiteTextNeverBreaks]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TimecodeTests testSiteTextReadsBack]' passed (0.000 seconds).
	 Executed 7 tests, with 0 failures (0 unexpected) in 0.003 (0.004) seconds
Test Case '-[AnimeLibTests.TranslationQualityTests testBestNotAboveTheLimit]' passed (0.001 seconds).
Test Case '-[AnimeLibTests.TranslationQualityTests testLimitAboveAll]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TranslationQualityTests testLimitBelowAllTakesTheLowest]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TranslationQualityTests testNoLimitTakesTheBest]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TranslationQualityTests testNoQualities]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.TranslationQualityTests testQualitiesSortedBestFirst]' passed (0.000 seconds).
	 Executed 6 tests, with 0 failures (0 unexpected) in 0.002 (0.004) seconds
Test Case '-[AnimeLibTests.WatchRuleTests testEndingAtOrAfterTheEndIsIgnored]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testEndingBeforeTheMiddleIsIgnored]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testHalfAMinuteBeforeTheEnding]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testNothingWatchedOrNoLength]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testProgressUsesTheRule]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testShortEpisodes]' passed (0.000 seconds).
Test Case '-[AnimeLibTests.WatchRuleTests testWithoutEndingTheLast90Seconds]' passed (0.000 seconds).
	 Executed 7 tests, with 0 failures (0 unexpected) in 0.003 (0.004) seconds
	 Executed 50 tests, with 0 failures (0 unexpected) in 0.035 (0.046) seconds
	 Executed 50 tests, with 0 failures (0 unexpected) in 0.035 (0.047) seconds
STAGE1 back swipe: back exists=false hittable=false; menu exists=false hittable=false; bug reproduced=true
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledBackSwipeKeepsButtons]' passed (12.908 seconds).
STAGE1 zoom dismiss: back exists=false hittable=false; menu exists=false hittable=false; bug reproduced=true
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledZoomDismissKeepsButtons]' passed (12.035 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testCollapseToMiniAndBack]' passed (16.096 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenEpisodeShowsPlayer]' passed (11.792 seconds).
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenTitleAndBack]' passed (13.381 seconds).
	 Executed 5 tests, with 0 failures (0 unexpected) in 66.213 (66.218) seconds
	 Executed 5 tests, with 0 failures (0 unexpected) in 66.213 (66.219) seconds
	 Executed 5 tests, with 0 failures (0 unexpected) in 66.213 (66.220) seconds
** TEST EXECUTE SUCCEEDED **
```
