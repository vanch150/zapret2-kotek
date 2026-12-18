<p align="center">
  <img src="docs/readme_banner.png" alt="Zapret2 Kotek" width="100%" />
</p>

<p align="center">
  <a href="https://github.com/vanch150/zapret2-kotek/releases/latest"><strong>Скачать v1.3.5</strong></a> ·
  <a href="https://github.com/vanch150/zapret2-kotek/releases">Все выпуски</a> ·
  <a href="#установка">Установка</a> ·
  <a href="#интерфейс">Интерфейс</a> ·
  <a href="#google-antigravity">Antigravity</a> ·
  <a href="LICENSE">Лицензия MIT</a>
</p>

<p align="center">
  <img src="docs/screenshots/home.png" alt="Главное окно Zapret2 Kotek" width="96%" />
</p>

## Зачем эта сборка

Исходный [zapret2](https://github.com/bol-van/zapret2) работает из командной строки. Для подбора стратегии приходится по очереди запускать `.bat`-файлы, отдельно настраивать Telegram, нейросети и воспроизведение видео в браузере, а иногда и устранять конфликты с VPN или античитом.

В **Zapret2 Kotek** эти настройки собраны в одном окне. Программа работает в Windows 10 и 11. Исходный код открыт. Стратегии и списки доменов можно редактировать вручную.

## Что внутри

| Раздел | Как это работает |
| :--- | :--- |
| Подбор стратегий | Программа проверяет 14 рекомендуемых конфигов `zapret2` на YouTube, Discord, 7TV и Cloudflare и за 15–30 с включает рабочий. Всего в комплекте 31 стратегия (ещё 17 лежат в архиве). Можно проверить все варианты без смены текущего, собрать гибрид или пройти конструктор под сложные сети. Кнопка «Остановить» прерывает задачу и восстанавливает прежнюю службу. |
| Telegram и нейросети | Встроен локальный MTProto-прокси для Telegram Desktop (написан на C#, слушает только `127.0.0.1:1443`). Для ИИ-сервисов (Gemini, ChatGPT, Copilot, Grok, Perplexity, Cursor / Windsurf, а также включаемые вручную Claude и Google Antigravity) работает SmartDNS через точечные правила Windows NRPT. Банки и игры идут напрямую. |
| Работа с VPN и играми | Клиенты WARP, Happ, WireGuard, AmneziaWG и OpenVPN исключаются на уровне сетевых интерфейсов через фильтр WinDivert, поэтому split-tunnel VPN не мешает обходу. Перед запуском игр со строгим античитом (Vanguard, FACEIT, EAC, BattlEye) обход можно временно выгрузить вместе с драйвером кнопкой «Пауза». |
| Открытая основа | Движок `winws2.exe` и драйвер WinDivert взяты из [bol-van/zapret2](https://github.com/bol-van/zapret2), списки доменов и фейки опираются на [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube). Обновления выходят только в этом репозитории и сверяются по `SHA256SUMS.txt`. |

> [!WARNING]
> Windows Defender и другие антивирусы могут определять подписанный драйвер `WinDivert` как `HackTool/WinDivert` или `RiskTool`. Это распространённое ложное срабатывание для сборок на базе `zapret`. Скачивайте архив только со страницы [Releases](https://github.com/vanch150/zapret2-kotek/releases) и при необходимости добавьте папку программы в исключения.

## Установка

1. Скачайте `zapret2-kotek-v1.3.5.zip` со страницы [Releases](https://github.com/vanch150/zapret2-kotek/releases/latest) и распакуйте архив в папку, путь к которой содержит только латинские буквы и цифры, например `C:\Zapret2`.
2. Запустите `!_START_KOTEK.bat` и подтвердите права администратора. Окно откроется без консоли за пару секунд.
3. Нажмите «Подобрать стратегию» (или «Автонастройка ПК» на вкладке «Стратегии»). Службы обхода и прокси запустятся в фоне. После этого окно можно закрыть: при следующей загрузке Windows службы запустятся автоматически.

Чтобы полностью удалить программу вместе со службами, драйвером, правилами DNS и записями в `hosts`, откройте вкладку «Приложение» и нажмите «Удалить» либо запустите `UNINSTALL.bat` из корня папки.

## Интерфейс

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/strategies.png" alt="Вкладка Стратегии" />
      <br /><sub>Стратегии и результаты проверки</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/ai.png" alt="Вкладка Нейросети (ИИ)" />
      <br /><sub>Нейросети (ИИ) и вход в Antigravity</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/network.png" alt="Вкладка Сеть и списки" />
      <br /><sub>Адаптеры, VPN и списки сайтов</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/settings.png" alt="Вкладка Приложение" />
      <br /><sub>Обновление, диагностика и журнал</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/lists_dialog.png" alt="Свои списки сайтов" />
      <br /><sub>Редактор своих списков сайтов</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/nlm_dialog.png" alt="Исключение VPN-адаптеров" />
      <br /><sub>Выбор адаптеров для WinDivert</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/antigravity_dialog.png" alt="Обзор Google Antigravity" />
      <br /><sub>Обзор Google Antigravity (встроен в Котек)</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/antigravity_wizard.png" alt="Шаг 3 мастера Google Antigravity" />
      <br /><sub>Шаг 3 при установленном отдельном Helper</sub>
    </td>
  </tr>
</table>

## Google Antigravity

Откройте «Нейросети (ИИ)» (или нажмите «Google Antigravity» на «Главной»). Для запуска приложения и проверки последнего входа дополнительный модуль не нужен.

Кнопка «Открыть Antigravity» сверяет цифровую подпись Google LLC и запускает программу. Статус входа Котек читает из локального журнала `language_server.log`. Наличие токена ещё не означает, что у аккаунта есть доступ к сервису. Если Google отказал по региону, проверьте [страну выбранного аккаунта](https://policies.google.com/terms) и [условия доступа](https://antigravity.google/docs/faq/): переустановка модуля страну аккаунта не изменит.

[Kotek Antigravity Helper](https://github.com/vanch150/kotek-antigravity-helper) выпускается отдельно и устанавливается в `modules\antigravity\`. В архив Котека модуль не входит. Чтобы его подключить, нажмите в обзоре «Настроить сеть и модуль» и укажите ZIP из [релизов Helper](https://github.com/vanch150/kotek-antigravity-helper/releases/latest). Перед распаковкой программа проверяет пути файлов и наличие `antigravity_helper.ps1`, причём архивы с общей вложенной папкой тоже подходят.

После установки Helper на шаге «3. Патч и вход» появляются три блока: применение патча с резервными копиями `*.agybak`, помощь со входом («Вход AI Pro (tier-fix)», «Сброс и вход через CLI», «Проверить вход») и перенос рабочей сессии через зашифрованный паролем файл `.agysess`.

Пока открыт обзор, Котек каждые 10 мин сверяет версию модуля и хеш файла сигнатур с данными на GitHub. При включённом автопатче сверка идёт и в фоне, пока запущен Котек. Сама проверка ничего не скачивает и не заменяет. Надпись «Сигнатуры совпадают» подтверждает совпадение файлов. Совместимость с новой версией Antigravity нужно проверять отдельно.

## Полезно знать

Это не VPN. Программа не шифрует трафик и не скрывает ваш IP-адрес. Она обходит фильтрацию на стороне провайдера и не открывает сайты, закрытые по региону самим сервисом (кроме выбранных нейросетей через SmartDNS).

Блокировки у провайдеров меняются. Если YouTube или Discord снова перестали грузиться, откройте вкладку «Стратегии» и запустите подбор заново.

Если ролики на YouTube бесконечно буферизуются или не загружаются смайлы 7TV, на «Главной» в блоке «Если что-то тормозит» включите «Режим совместимости (без QUIC)» для браузеров и «Починку видео YouTube (YouTube WS)» для серверов `googlevideo.com`.

При первом запуске программа предлагает отправлять анонимные отчёты об ошибках и срабатывании стратегий. От отправки отчётов можно отказаться сразу или отключить её позже на вкладке «Приложение». Локальные пути, IP-адреса и ваши списки сайтов не отправляются.

<details>
<summary>Технические детали</summary>

| Часть | Состав |
| :--- | :--- |
| Ядро | `bin\winws2.exe` из [bol-van/zapret2](https://github.com/bol-van/zapret2) ([1.0.9](https://github.com/bol-van/zapret2/releases/tag/v1.0.9)), Lua-модули (`lua\`, включая `wssize-retry.lua`, `wssize-compensate.lua`, `quic-upgrade.lua`) и фильтры `bin\filters\windivert_part.*`. Списки и `.bin`-фейки на базе [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (2.0.0). |
| Интерфейс | WPF (`1320×980`) с пятью адаптивными вкладками, системным акцентом Windows DWM, тихим запуском через `utils\launch_gui.vbs`, общим пулом фоновых потоков `RunspacePool` (от 1 до 3), кнопкой «Остановить» и просмотрщиком журнала со скрытием секретов (`utils\gui_log_dialog.ps1`). На небольших экранах колонки перестраиваются, а диалоги не выходят за пределы рабочей области. |
| Стратегии и замеры | 14 рекомендуемых конфигов (`strategies\`) и 17 архивных (`configs_archive\`), режим YouTube WS (`utils\youtube_ws.enabled`), замеры с флагом `curl -q --noproxy '*'`, проверка отсечки TCP 16–20 КБ (`utils\diag_report.ps1`), сборка гибрида (`utils\deep_optimize.ps1`) и конструктор (`utils\strategy_builder.ps1`). |
| Telegram Proxy | Исходник на C# 5 (`utils\TgWsProxyService.cs`, собирается системным `.NET 4.x csc.exe`). Служба `zapret-tgws` работает под `NT AUTHORITY\NetworkService` на `127.0.0.1:1443`. По умолчанию включён режим `cfonly` с параллельной гонкой `ws://:80` и `wss://:443`, раздельным кэшем маршрутов для каждого DC и ротацией при зависании передачи. |
| Обход ИИ | Правила Windows NRPT (`utils\ai_bypass_helper.ps1`) и пул SmartDNS из пяти IP-адресов трёх провайдеров (`Pereval`, `Malw.link`, `DNS-AI` в `lists\ai-dns-pool.txt`). Котек различает раздельное и полное туннелирование VPN и может приостанавливать действие правил при полном туннелировании. |
| Обновления | `utils\self_update.ps1` проверяет `SHA256SUMS.txt`, версию и состав архива перед остановкой служб, защищён от Zip-Slip и сохраняет пользовательские списки (`*-user.txt`, `ai-custom-domains.txt`, `targets.txt`). При ошибке замены файлов или запуска службы пытается вернуть прошлую версию; если откат не завершился, показывает путь к резервной копии. Задача автоматического обновления добавляется в Планировщик заданий Windows и выполняется во время простоя компьютера. |
| Консоль | Без графического окна программа запускается командой `!_START_KOTEK.bat --cli`. |

</details>

## Основа проекта и лицензия

Код проекта распространяется под лицензией [MIT](LICENSE). Сведения о сторонних компонентах собраны в [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

- [bol-van/zapret2](https://github.com/bol-van/zapret2) (MIT) — движок `winws2.exe`, Lua-библиотеки и фильтры.
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (MIT) — списки доменов, IPSet, `.bin`-фейки и базовые стратегии.
- [WinDivert](https://github.com/basil00/WinDivert) (LGPLv3 / GPLv2) — драйвер пакетной фильтрации для Windows.

## Правовая информация

Программа работает локально на компьютере пользователя и меняет параметры сетевых пакетов только на его устройстве. Она не хранит сторонний контент и не обращается к чужим серверам с целью их модификации. Код передаётся «как есть» (AS IS) без гарантий по условиям лицензии [MIT](LICENSE). Ответственность за использование программы и соблюдение законодательства своей страны лежит на пользователе.
