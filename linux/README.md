# Bubble Zip для Ubuntu

То же приложение, что и на Windows: C#, .NET 10, окно на Avalonia. Работает в Ubuntu и Kubuntu 22.04, 24.04 и 26.04, пакет один. Окно и ядро общие и лежат в `windows/src`, здесь только то, что касается самой системы.

## Установка и удаление

```bash
sudo apt install ./Bubble-Zip-<версия>-amd64.deb
```

Удалить можно тремя способами: «Удалить Bubble Zip» в списке приложений, **Настройки → Удалить защиту** в самой программе или `sudo apt remove bubble-zip`. Стена и служба убираются, чужие VPN, которые отключал Bubble Zip, возвращаются как были. Сохранённые подключения остаются в `~/.config/bubble-zip`; первые два способа спросят, стереть ли и их.

Программа не открывается, а интернета нет: «Bubble Zip - выключить защиту» в списке приложений или `sudo bubblezip-service off`.

## Чем отличается от Windows

| | Windows | Linux |
|---|---|---|
| Стена | WFP | таблица `inet bubblezip` в nftables |
| Стена до сети при загрузке | фильтры WFP | `bubblezip-wall.service` |
| Служба | `BubbleZip` | `bubblezip.service`, сокет `/run/bubblezip/service.sock` |
| Движки | от имени SYSTEM | от пользователя `bubblezip`, только нужные права |
| Пароли | DPAPI | AES-256-GCM, ключ в связке ключей (Secret Service) |
| DNS | адаптер туннеля | systemd-resolved, домен `~.` на туннеле |
| Чужие VPN | реестр, службы, задачи | systemd, `~/.config/autostart`, NetworkManager, прокси GNOME |
| Правила по программам | путь к `.exe` | путь к файлу; Snap, Flatpak и AppImage учтены |

Чего нет: поля с паролями не прячутся от снимков экрана (в Linux для этого нет общего способа). Проверки брандмауэра Windows и старых скриптов не нужны.

Служба отвечает только программе из своей папки, запущенной вошедшим пользователем. Это защита от случайностей: вредоносная программа с правами того же пользователя может подменить окно, как и на других системах. Настройки с путями к файлам служба не принимает, поэтому прав root через неё не получить.

Пакет один для 22.04, 24.04 и 26.04, поэтому ключи утилит берутся те, что есть в самой старой версии: в 22.04 `notify-send` не знает `--action`, а `zenity` — `--icon`. Для новой Ubuntu проверьте имя её `libicu` в `packaging/debian/control`.

Что не проверено: живой рабочий стол GNOME, IPv6, сборка для ARM, запрос пароля `pkexec` при удалении из меню.

## Сборка и проверки

```bash
bash linux/packaging/build.sh         # build/Bubble-Zip-<версия>-amd64.deb; нужны .NET SDK 10, curl, unzip
dotnet test windows/tests/BubbleZip.Tests
dotnet test linux/tests/BubbleZip.Linux.Tests
sudo bash linux/tests/live.sh <папка> # настоящий туннель и стена в отдельной сети, см. .github/workflows/linux.yml
```

Тексты, где упоминается Windows, для Linux заменяют `en.linux.strings` и `ru.linux.strings`.
Обновление ищет в выпуске файл `Bubble-Zip-<версия>-amd64.deb` и его подпись `.sig`. Без них программа считает, что обновлений нет. Номер в `packaging/REVISION` растёт, когда меняется только пакет.
