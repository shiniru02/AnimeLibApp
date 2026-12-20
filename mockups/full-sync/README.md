# Синхронизация

Изменения уходят сразу. Если на двух устройствах выбрано разное, остаётся более позднее.

| Что переносится | Тест | Настоящий Google Диск, iPhone ↔ iPad |
|---|---|---|
| История и место просмотра | `testFresherSpotWins`, `testTwoDevicesMeet` | ✅ |
| Отметка «просмотрено» | `testMarksGoOverTheDrive` | ✅ поставлена во время просмотра, приложение сразу закрыто |
| Снятая отметка | `testMarksGoOverTheDrive` | не проверялось, только тест |
| Убранное из «Продолжить» | `testHiddenTitleIsTakenFromAnotherDevice` | ✅ |
| Озвучка тайтла | `testAppTakesSettingsAndDubs` | ✅ |
| Любимая озвучка ★ | `testStarTakenOffIsTakenOffEverywhere` | ✅ поставлена; снятие только тестом |
| Опенинги и эндинги | `testAppTakesFoundSkips` | ✅ записи для проверки внесены вручную |
| Настройки | `testAppTakesSettingsAndDubs` | ✅ качество, автопереход, картинка в картинке; остальные идут тем же путём |
| «Удалять просмотренные серии», перевод названий серий, «Хранить вход в AnimeLib» | `testAppTakesListsAndTheRestOfTheSettings` | ✅ новое |
| Порядок серий у каждого тайтла | `testAppTakesListsAndTheRestOfTheSettings` | ✅ новое |
| Порядок и скрытие списков в Библиотеке | `testAppTakesListsAndTheRestOfTheSettings` | ✅ новое |
| Недавние запросы в поиске | `testAppTakesListsAndTheRestOfTheSettings` | ✅ новое |
| Тайтлы, привязанные в Kiku | `testAppTakesListsAndTheRestOfTheSettings` | только тест, новое |
| Сохранённые версии | `testTwoDevicesMeet` | ✅ |
| Возврат к версии: меняется на всех устройствах | `testRestoredSpotsWinOnOtherDevices`, `testRestoredMarksWinOnOtherDevices`, `testListsMadeSinceTheVersionGo` | ✅ место просмотра и настройки; отметки только тестом |

Не переносятся: обложки в ряд, скачанные серии, вход в AnimeLib и Kiku (вход в AnimeLib хранится в версиях, если включено), сама галочка синхронизации и место хранения.

«Новое» появится в следующей версии, в 2.50 этого нет.

Не проверено: два устройства, открытые одновременно (на Маке симуляторы запускались по очереди), и iOS 26.3.

![iPhone](../sync-tab/1-sync.png)
