# Этап 4: отчёт

19.12.2026. Релиз **AnimeLib 2.44 (91)**: https://github.com/shiniru02/AnimeLibApp/releases/tag/v2.44. В него вошла и правка полосы (582d56d).

## Перед началом

Звук после перезагрузки Мака работает, серия идёт, опенинг пропускается. Настоящие ссылки на видео возвращены в тесты (b2403a2).

## Что сделано

1. Паузы «наугад» заменены на настоящие события. Полная таблица: [table.md](table.md).
2. Открытие подготовленной серии больше не спрашивает плеер из главного потока, где он стоит и сколько загрузил. Эти данные приложение получает заранее, по сообщениям самого плеера.
3. Новый тест `testReopenRightAfterClose`: закрыть плеер и сразу открыть другую серию.

## Тесты

| Прогон | Результат |
|---|---|
| Все тесты | 56 из 56 |
| Тесты плеера, 5 раз подряд | 15 из 15 |
| Быстро закрыть и открыть поиск, паузы 0–0,7 с (временная проверка, не в main) | 48 из 48, старый код тоже 48 из 48 |
| Закрыть плеер и открыть ту же или другую серию, паузы 0–1 с (временная проверка, не в main) | 26 из 26, старый код тоже 26 из 26 |

Страховка закрытия ни разу не сработала, зависаний в журналах нет.

## Проверено руками

| Что | Где | Результат |
|---|---|---|
| Открыть готовую серию | iPhone 18 Pro Max | Видео пошло через 0,1 с |
| Закрыть крестиком и сразу открыть снова | iPhone | Идёт с того же места |
| Закрыть мини-окно свайпом вниз | iPhone | Закрылось |
| Поиск | iPhone | Клавиатура выезжает вместе с полем |
| Свайп назад с отменой поверх строки серии, 2 раза | iPhone | Серия не открылась, «назад» и «⋯» на месте, строка потом нажимается |
| Картинка в картинке с открытого плеера и из мини-окна | iPad Pro 11" | Запускается, возвращается в приложение |

## Чего проверка не покрыла

- **Само зависание повторить не удалось:** после перезагрузки Мака оно не возникает. Убрано то ожидание, которое было видно в снимке зависания на этапе 1. Команды «играть» и включение звука по-прежнему идут из главного потока, поэтому полностью исключить такое зависание нельзя.
- Симулятор iPhone не поддерживает картинку в картинке, поэтому на iPhone она не проверена.
- На настоящем телефоне ничего не запускалось.
- Одно очень быстрое нажатие на «Поиск» сразу после закрытия поиска не сработало: кнопка в этот момент ещё возвращалась на место. Было ли так в старом коде, не проверено; сама кнопка на этом этапе не менялась.

## Коммиты в main

- `b570157` поиск
- `0b2fcc9` свайп назад
- `1a4b471` закрытие плеера и картинка в картинке
- `035a6d0` открытие серии без ожидания
- `fd6e318` новый тест
- `4ee7744` версия 2.44 (91)

## Скриншоты

![Серия открыта сразу после закрытия](reopened.png)
![Мини-окно](mini.png)
![Картинка в картинке](pip.png)
![Поиск](search.png)

## Список тестов

```
Test Case '-[AnimeLibTests.BackupCodingTests testBrokenValueFailsTheDecode]' passed
Test Case '-[AnimeLibTests.BackupCodingTests testFromUserDefaults]' passed
Test Case '-[AnimeLibTests.BackupCodingTests testOtherTypesAreLeftOut]' passed
Test Case '-[AnimeLibTests.BackupCodingTests testRoundTrip]' passed
Test Case '-[AnimeLibTests.BackupCodingTests testWholeDoubleComesBackAsTheSameNumber]' passed
Test Case '-[AnimeLibTests.BackupCodingTests testWrapsWhatSettingsHold]' passed
Test Case '-[AnimeLibTests.JSONTests testBooleansAreNotNumbers]' passed
Test Case '-[AnimeLibTests.JSONTests testDataUnwrap]' passed
Test Case '-[AnimeLibTests.JSONTests testFindAnimeInCatalog]' passed
Test Case '-[AnimeLibTests.JSONTests testFindAnimeLimit]' passed
Test Case '-[AnimeLibTests.JSONTests testFindAnimeSkipsRootAndRepeats]' passed
Test Case '-[AnimeLibTests.JSONTests testParseCatalog]' passed
Test Case '-[AnimeLibTests.JSONTests testParseEmptyAndBroken]' passed
Test Case '-[AnimeLibTests.JSONTests testTypesReadLoosely]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testCloseMarksJoin]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testEndingByPlaceInTheEpisode]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testHoursAndPlainSeconds]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testNoMarks]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testSavedPage]' passed
Test Case '-[AnimeLibTests.KodikSkipParseTests testTooShortAndBrokenPartsAreSkipped]' passed
Test Case '-[AnimeLibTests.ListFoldersTests testAllSumsTheCounts]' passed
Test Case '-[AnimeLibTests.ListFoldersTests testBuiltInLists]' passed
Test Case '-[AnimeLibTests.ListFoldersTests testKikuStatusBySiteName]' passed
Test Case '-[AnimeLibTests.ListFoldersTests testKikuStatusIgnoresCase]' passed
Test Case '-[AnimeLibTests.ListFoldersTests testOwnListsHaveNoKikuStatus]' passed
Test Case '-[AnimeLibTests.ShikimoriIdTests testDetailsReadIt]' passed
Test Case '-[AnimeLibTests.ShikimoriIdTests testDigitsInTheHostDoNotCount]' passed
Test Case '-[AnimeLibTests.ShikimoriIdTests testFromLinks]' passed
Test Case '-[AnimeLibTests.ShikimoriIdTests testNothing]' passed
Test Case '-[AnimeLibTests.ShikimoriIdTests testOtherShapes]' passed
Test Case '-[AnimeLibTests.TimecodeTests testDisplayNeverBreaks]' passed
Test Case '-[AnimeLibTests.TimecodeTests testDisplay]' passed
Test Case '-[AnimeLibTests.TimecodeTests testSecondsFromNothing]' passed
Test Case '-[AnimeLibTests.TimecodeTests testSecondsFromSiteText]' passed
Test Case '-[AnimeLibTests.TimecodeTests testSiteTextNeverBreaks]' passed
Test Case '-[AnimeLibTests.TimecodeTests testSiteTextReadsBack]' passed
Test Case '-[AnimeLibTests.TimecodeTests testSiteText]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testBestNotAboveTheLimit]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testLimitAboveAll]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testLimitBelowAllTakesTheLowest]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testNoLimitTakesTheBest]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testNoQualities]' passed
Test Case '-[AnimeLibTests.TranslationQualityTests testQualitiesSortedBestFirst]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testEndingAtOrAfterTheEndIsIgnored]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testEndingBeforeTheMiddleIsIgnored]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testHalfAMinuteBeforeTheEnding]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testNothingWatchedOrNoLength]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testProgressUsesTheRule]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testShortEpisodes]' passed
Test Case '-[AnimeLibTests.WatchRuleTests testWithoutEndingTheLast90Seconds]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledBackSwipeKeepsButtons]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testCancelledZoomDismissKeepsButtons]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testCollapseToMiniAndBack]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenEpisodeShowsPlayer]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testOpenTitleAndBack]' passed
Test Case '-[AnimeLibUITests.AnimeLibUITests testReopenRightAfterClose]' passed
```
