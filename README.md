<p align="center">
  <img src="utils/kotek_happy.png" width="96" alt="Котек" />
</p>

<h1 align="center">Zapret2 Kotek</h1>

<p align="center">
  Настольная сборка <a href="https://github.com/bol-van/zapret2">zapret2</a> для Windows с нормальным интерфейсом, автоподбором стратегий, локальным Telegram-прокси и доступом к ИИ-сервисам.
</p>

<p align="center">
  <a href="https://github.com/vanch150/zapret2-kotek/releases/latest"><strong>Скачать v1.3.1</strong></a> ·
  <a href="https://github.com/vanch150/zapret2-kotek/releases">Все релизы</a> ·
  <a href="#зачем-этот-проект">О проекте</a> ·
  <a href="#быстрый-старт">Установка</a> ·
  <a href="LICENSE">MIT</a>
</p>

![Главное окно Zapret2 Kotek](docs/screenshots/home.png)

## Зачем этот проект

Сам по себе [zapret2](https://github.com/bol-van/zapret2) — отличный инструмент, но в базовом виде это консольная утилита и десятки `.bat`-файлов, которые нужно перебирать вручную, а потом ещё отдельно разбираться с Telegram, нейросетями, сломанным YouTube в браузере и конфликтами с VPN или античитами.

**Zapret2 Kotek** делался как сборка «поставил и забыл» для обычных домашних ПК на Windows 10/11: без возни в терминале, но с открытым кодом и возможностью тонко всё настроить, если нужно.

## Чем отличается от обычных батников

- **Умный быстрый подбор и 5-минутный Конструктор вместо ручного перебора.** Программа сама тестирует 14 рекомендуемых стратегий `zapret2` (+ 17 в архиве, всего 31) на вашем интернете (YouTube, Discord, 7TV, Cloudflare) и за 15–30 секунд включает рабочую, не сбрасывая остальные настройки. Для сложных провайдеров в меню «Ещё ▾» есть проверка всех 31 стратегии без смены текущей, синтез персонального гибрида и пошаговый «Конструктор с нуля», а любую задачу можно прервать кнопкой «Остановить» с возвратом прежней службы.
- **Telegram и нейросети без сторонних VPN.** Внутрь встроен собственный локальный MTProto-прокси для Telegram Desktop (написан на C#, работает только на `127.0.0.1`) и бесшовный «Обход ИИ» для нейросетей (Gemini, ChatGPT, Claude, Copilot, Grok, Perplexity, Cursor / Windsurf, а также Google Antigravity с упрощённым мастером, авто-репатчем после обновлений IDE и подключаемым [модулем для РФ-аккаунтов](https://github.com/vanch150/kotek-antigravity-helper)). Работает параллельно со split-tunnel VPN, не ломает системный DNS и оставляет банки и игры напрямую.
- **Уживается с играми и VPN.** Популярные VPN-клиенты (WARP, Happ, WireGuard, AmneziaWG, OpenVPN) исключаются на уровне сетевых интерфейсов (WinDivert) и работают параллельно с обходом без пауз. Если нужно зайти в игру со строгим античитом (Vanguard, FACEIT, EAC, BattlEye), обход можно полностью выгрузить вместе с драйвером в один клик, а потом так же вернуть.
- **Всё открыто и проверяется.** Движок `winws2.exe` и драйвер `WinDivert` взяты напрямую из [bol-van/zapret2](https://github.com/bol-van/zapret2), списки и фейки — на базе [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube). Обновления выходят только здесь и проверяются по контрольным суммам `SHA256SUMS.txt`.

> [!WARNING]
> **Про антивирус:** Windows Defender и антивирусы часто отмечают подписанный драйвер `WinDivert` как `HackTool/WinDivert` или `RiskTool`. Это стандартное ложное срабатывание для всех сборок на базе `zapret`. Скачивайте архив только из раздела [Releases](https://github.com/vanch150/zapret2-kotek/releases) этого репозитория и при необходимости добавьте папку программы в исключения.

## Быстрый старт

1. Скачайте `zapret2-kotek-v1.3.1.zip` со страницы [Releases](https://github.com/vanch150/zapret2-kotek/releases/latest) и распакуйте в папку с английским путём (например, `C:\Zapret2`).
2. Запустите `!_START_KOTEK.bat` и подтвердите права администратора — интерфейс откроется тихо и без мигания консоли за ~1 секунду.
3. Нажмите «Подобрать» (или выберите «Полная автонастройка ПК» в меню «Ещё ▾» на вкладке «Стратегии») — службы обхода и прокси поднимутся и заработают в фоне. После этого окно можно закрыть, при перезагрузке ПК всё стартует само.

Удалить программу полностью (включая службы, драйвер, правила DNS и `hosts`) можно из настроек приложения или файлом `UNINSTALL.bat` в корне папки.

## Интерфейс

<table>
<tr>
<td width="50%">
<img src="docs/screenshots/strategies.png" alt="Вкладка Стратегии" />
<p align="center"><sub>Стратегии и результаты проверки</sub></p>
</td>
<td width="50%">
<img src="docs/screenshots/settings.png" alt="Вкладка Настройки" />
<p align="center"><sub>Настройки, диагностика и автообновление</sub></p>
</td>
</tr>
<tr>
<td width="50%">
<img src="docs/screenshots/lists_dialog.png" alt="Свои списки сайтов" />
<p align="center"><sub>Редактор своих списков сайтов</sub></p>
</td>
<td width="50%">
<img src="docs/screenshots/nlm_dialog.png" alt="Исключение VPN-адаптеров" />
<p align="center"><sub>Исключение VPN-адаптеров (WinDivert)</sub></p>
</td>
</tr>
<tr>
<td colspan="2" align="center">
<img src="docs/screenshots/antigravity_dialog.png" width="620" alt="Мастер настройки Google Antigravity" />
<p align="center"><sub>Мастер настройки и патчер Google Antigravity (Шаг 3)</sub></p>
</td>
</tr>
</table>

## Что стоит учитывать

- **Это не VPN.** Программа не шифрует трафик и не скрывает ваш IP-адрес. Она обходит блокировки со стороны провайдера, но не открывает сервисы, которые сами закрыли доступ по региону (исключение — выбранные нейросети в разделе «Обход ИИ»).
- **Блокировки меняются.** Если стратегия перестала помогать, нужно просто запустить подбор заново.
- **YouTube в браузере.** Если видео всё равно крутится бесконечно или не грузятся смайлы 7TV, на Главной в разделе «Если что-то тормозит» есть «Режим совместимости (без QUIC)» для браузеров и точечный антифриз «Починка видео YouTube (YouTube WS)» для серверов `googlevideo.com`.
- **Приватность.** При первом запуске программа предлагает анонимные отчёты об ошибках и срабатывании стратегий (отказ в 1 клик, можно отключить в любой момент в Настройках; IP, пути и списки сайтов не отправляются).

<details>
<summary>Под капотом (для тех, кому интересна техническая часть)</summary>

- **Ядро:** `bin\winws2.exe` из [bol-van/zapret2](https://github.com/bol-van/zapret2) (1.0.8), Lua-скрипты (`lua\`, включая `wssize-retry.lua`, `wssize-compensate.lua` и `quic-upgrade.lua`) и ядерные фильтры `bin\filters\windivert_part.*`. Списки и `.bin`-фейки на базе [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (2.0.0).
- **Интерфейс и запуск:** WPF-интерфейс (`1320×980`) в стиле Material Design 3 × Windows 11 Mica с адаптивным акцентом DWM, ускоренным холодным стартом (~1 с), тихим лаунчером `utils\launch_gui.vbs`, фоновым применением настроек без фризов, кнопкой «Остановить» и просмотрщиком журнала с маскировкой секретов (`utils\gui_log_dialog.ps1`).
- **Стратегии и диагностика:** 14 рекомендуемых стратегий (`strategies\`) и 17 обновлённых в архиве (`configs_archive\`, 31 всего), точечный режим **YouTube WS** (`utils\youtube_ws.enabled`), бенчмарк с изоляцией от системных прокси (`curl -q --noproxy '*'`), проверка 256-КБ скорости по `speed.cloudflare.com` и объёма/скорости YouTube, диагностика отсечки TCP 16–20 КБ (`utils\diag_report.ps1`), синтез гибрида (`utils\deep_optimize.ps1`) и 5-минутный пошаговый Конструктор с нуля (`utils\strategy_builder.ps1`).
- **Telegram Proxy:** C# 5 сервис (`utils\TgWsProxyService.cs`, собирается системным `.NET 4.x csc.exe`), служба `zapret-tgws` под `NT AUTHORITY\NetworkService`, loopback `127.0.0.1:1443`, режимы `cfonly` (по умолчанию) / `direct`, равноправная гонка `ws://:80` и `wss://:443`.
- **Обход ИИ:** точечные правила Windows NRPT (`utils\ai_bypass_helper.ps1`) на пул SmartDNS из 3 провайдеров / 5 IP (`Pereval`, `Malw.link`, `DNS-AI` в `lists\ai-dns-pool.txt`) с различением split-tunnel/full-tunnel VPN, исключением LAN/mesh-сетей и опциональной автопаузой при full-tunnel VPN.
- **Автообновление:** `utils\self_update.ps1` с обязательной проверкой `SHA256SUMS.txt` (fail-closed), защитой от Zip-Slip, сохранением пользовательских списков (`*-user.txt`, `ai-custom-domains.txt`, `targets.txt`) и задачей Планировщика в простое ПК.
- **CLI:** для работы без GUI поддерживается `!_START_KOTEK.bat --cli`.

</details>

## Основа проекта и лицензия

Код распространяется под лицензией [MIT](LICENSE). Информация о сторонних компонентах вынесена в [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [bol-van/zapret2](https://github.com/bol-van/zapret2) (MIT) — движок `winws2.exe`, Lua-библиотеки и ядерные фильтры.
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (MIT) — базы доменов/IPSet, `.bin`-фейки и базовые стратегии.
- [WinDivert](https://github.com/basil00/WinDivert) (LGPLv3 / GPLv2) — драйвер пакетной фильтрации для Windows.

## Правовая информация

Утилита работает исключительно локально на компьютере пользователя и управляет параметрами сетевых пакетов на его устройстве. Программа не хранит и не распространяет сторонний контент, а также не модифицирует чужие серверы или сетевую инфраструктуру. Проект распространяется с открытым исходным кодом «как есть» (AS IS) без каких-либо гарантий под лицензией [MIT](LICENSE). Ответственность за использование программы и соблюдение законодательства своей страны несёт исключительно пользователь.
