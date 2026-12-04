# ENTITY BSS Stage 3 — статический отчёт

## Локальные проверки
- `Main.lua` успешно разобран Lua-парсером (`texlua` + `loadfile`): PASS.
- В интерфейсе объявлены 12 вкладок: Overview, Farming, Farm Settings, Convert, Combat, Quests, Planters, Events, Toys, Robo Bear Challenge, Config, Debug.
- В экспортируемом дереве Atlas-конфигурации ровно 24 секции: autofarm, vars, detected, face, convert, planters, nectar, rewards, combat, snail, sprouts, puffshrooms, autoquest, hive, misc, dispensers, boosters, toys, memorymatch, beesmas, rbc, webhook, materials, antilag.
- Главная кнопка запускает/останавливает единый цикл задач.
- Подключённый приоритетный цикл: конвертация при пороге заполнения -> Mondo Chick (если включён и обнаружен) -> подбор видимого токена -> продолжение маршрута поля.
- Не подключённые модули явно помечены в интерфейсе и журнале, не отображаются как работающие.
- Поиск поля, генерация маршрута Snake, PathfindingService и Humanoid:MoveTo присутствуют.
- Нет RemoteEvent/RemoteFunction вызовов, записи CFrame, изменения WalkSpeed или телепортации.
- JSON-экспорт включает UI-настройки и отдельную 24-секционную Atlas-схему.
- Архив после упаковки проверен `unzip -t`.

## Не проверено в живой игре
- Запуск в клиенте Roblox/Bee Swarm Simulator.
- Фактическая структура FlowerZones, Collectibles, CoreStats, Honeycombs и Monsters на публичном сервере BSS.
- Подбор каждого класса токенов, реальная конвертация у улья и подход к Mondo Chick.
- Все остальные игровые контроллеры (Combat, Quests, Planters, Events, Toys, RBC) — пока конфигурационные модули, а не завершённые действия.

## Ограничения
- Границы поля берутся из крупнейшего плоского BasePart в модели FlowerZones. Для составных зон нужна проверка и возможная калибровка.
- Для процента рюкзака используется CoreStats.Pollen + Capacity/PollenCapacity/MaxPollen или UI ProgressLabel. При отсутствии этих данных автоконвертация не запускается.
- Свой улей ищется по ValueBase `Owner` или `OwnerName` со значением имени/ID игрока.
- Конфигурация сохраняется в JSON-поле вручную; постоянное сохранение между запусками ещё не реализовано.
