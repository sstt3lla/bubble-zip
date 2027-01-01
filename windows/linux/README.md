# Bubble Zip для Ubuntu

Бета. Ubuntu 24.04 и 26.04 с рабочим столом GNOME, x64 и ARM. Окно, маршруты и подключения это тот же код, что у Windows (`windows/src`). Своё у Linux только это:

| Что | Где |
|---|---|
| Служба и стена (systemd, nftables) | `windows/src/BubbleZip.ServiceLinux` |
| Значок в верхней панели, уведомления, список программ | `windows/src/BubbleZip.App/Linux` |
| Тексты, где у Windows сказано про Windows | `windows/src/BubbleZip.Core/linux.strings`, `ru.linux.strings` |
| Пакет `.deb` | `windows/linux`, сборка `build.sh` |
| Проверки | `windows/tests/BubbleZip.LinuxTests`, `BubbleZip.LiveLinux`, `.github/workflows/linux.yml` |

`BubbleZip.LiveLinux` закрывает сеть, запускать только на машине GitHub.

## Поставить, удалить, выключить аварийно

```bash
sudo apt install ./Bubble-Zip-<версия>-amd64.deb
sudo apt remove bubble-zip
sudo bubblezip off
```

Последняя команда нужна, если приложение не открывается и нет интернета. После неё все видят настоящий IP-адрес.

## Как держится защита

- Всё лежит в `/opt/bubble-zip`, менять файлы там может только root. Служба `bubblezip.service` отвечает приложению только из этой папки: кто на другом конце `/run/bubblezip/service.sock`, ей говорит ядро.
- sing-box и Xray работают от пользователя `bubblezip`, не от root. Стена (таблица `inet bubblezip`) выпускает его, туннель, точные адреса серверов и локальную сеть.
- `bubblezip-wall.service` ставит стену из `/var/lib/bubblezip/wall.nft` раньше, чем поднимется сеть.
- Имена сайтов systemd-resolved спрашивает только через туннель.

## Чего нет по сравнению с Windows

- Пароли лежат в файле, который открывает только учётная запись человека, но не зашифрованы.
- Открытый пароль попадает на снимок экрана.
- Обновление открывает страницу загрузки, пакет человек ставит сам.
- Программ из Flatpak нет в списке программ.
