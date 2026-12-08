# ADR-0006: headless-приёмка gdext и extension_list.cfg

Контекст: headless-прогоны проекта, ни разу не открытого в редакторе, молча
пропускали GDExtension (ClassDB не содержал ShipSim).Verbose-лог не упоминал
загрузку расширений вообще.

Причина: рантайм Godot грузит расширения по списку res://.godot/extension_list.cfg,
который создаёт только редактор при сканировании проекта.

Решение:
1. Файл .godot/extension_list.cfg коммитится в репо (git add -f), одна строка:
   res://shipyard_gdext.gdextension
2. CI перед приёмкой выполняет либо godot --headless --path shipyard-godot --import,
   либо создаёт этот файл вручную.
3. Канон приёмки — scene-mode (res://tests/acceptance_phase2.tscn); --script также
   работает после появления cfg, но не используется как канон.
4. Ранее ошибочно подозревались режим --script и пути в .gdextension — снято.

Статус: принято, проверено ACCEPTANCE PHASE 2: PASS (draft 1.000, GM 2.0,
tick 7200, hash b17deaa8baf4ec81, mesh 264, outward 1.000).