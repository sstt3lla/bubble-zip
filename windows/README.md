# Bubble Zip для Windows

То же приложение, что и на Mac: C#, .NET 10, окно на Avalonia. Значки, русские тексты и проверочные файлы общие с `app/`, версия одна на обе системы (файл `VERSION`). Как поставить: [INSTALL.md](INSTALL.md).

| Папка | Что внутри |
|---|---|
| `src/BubbleZip.Core` | Подключения, правила, настройки sing-box, песочница, логика ИИ-агентов |
| `src/BubbleZip.Service` | Служба `BubbleZip`: стена в Windows Filtering Platform, движок, чужие VPN |
| `src/BubbleZip.App` | Окно, мастер настройки, значок у часов |
| `src/BubbleZip.Mcp` | Мост MCP для ИИ-агентов |
| `tests/BubbleZip.Tests` | Тесты ядра и модели окна, идут и на Mac |
| `tests/BubbleZip.Live` | Живая проверка службы и стены. Закрывает сеть, запускать только на машине GitHub |
| `tests/BubbleZip.Shots` | Снимки всех экранов без дисплея, идут и на Mac |
| `installer` | Установщик (Inno Setup) и его проверка |

```bash
dotnet test windows/tests/BubbleZip.Tests
dotnet run --project windows/tests/BubbleZip.Shots -- shots
```

Окно без изменений в системе: `BubbleZip.exe --sandbox`, состояния: `--scenario error`, `paused`, `conflicts` и другие из `LaunchOptions.cs`.

Установщик собирает только GitHub Actions (`windows-installer.yml`), при выпуске его вызывает `publish.yml`. Собранные дома `.exe` в релиз не загружаются.

Новый видимый текст пишется по-английски в `L("…")`, перевод идёт в `ru.windows.strings`, если его нет в словаре Mac. Тест не пропустит текст без перевода.
