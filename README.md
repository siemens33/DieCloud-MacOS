<div align="center"><img src="resources/DieCloudeIcon.png" alt="" width="68">

## DieCloud 5.2 для macOS и Windows

**SoundCloud в отдельном окне. Плеер, эквалайзер и команды под рукой.**

![Предварительная версия 5.2.0](https://img.shields.io/badge/5.2.0-prerelease-c86648?style=flat-square) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-525963?style=flat-square) ![Windows x64 и ARM64](https://img.shields.io/badge/Windows-x64%20%2F%20ARM64-525963?style=flat-square)

[Скачать](#download) · [Интерфейс](#interface) · [Собрать из исходников](#build) · [Проверки](#checks)

</div>

![Экран приветствия DieCloud на macOS: тёмная тема, оранжевая звуковая волна и кнопка «Начать слушать».](docs/screenshots/welcome-macos.png)

<a id="download"></a>

### Скачать

**Публичный выпуск для macOS:** [скачать DieCloud 5.1.0 (DMG)](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.1.0/DieCloud-macos-universal.dmg) · [страница выпуска](https://github.com/siemens33/DieCloud-MacOS/releases/tag/v5.1.0).

**5.2.0 — предварительный релиз (prerelease).** [Страница выпуска](https://github.com/siemens33/DieCloud-MacOS/releases/tag/v5.2.0) · [Собрать самостоятельно](#build). Windows ещё требует нативных проверок; это не подтверждённый стабильный выпуск.

| Система | Установщик 5.2.0 | Без установки |
| :--- | :--- | :--- |
| macOS 14+ · Apple Silicon и Intel | [DieCloud-5.2.0-macos-universal.dmg](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.2.0/DieCloud-5.2.0-macos-universal.dmg) | — |
| Windows · x64 | [DieCloud-5.2.0-Setup-x64.exe](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.2.0/DieCloud-5.2.0-Setup-x64.exe) | [DieCloud-5.2.0-windows-x64.zip](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.2.0/DieCloud-5.2.0-windows-x64.zip) |
| Windows · ARM64 | [DieCloud-5.2.0-Setup-arm64.exe](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.2.0/DieCloud-5.2.0-Setup-arm64.exe) | [DieCloud-5.2.0-windows-arm64.zip](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.2.0/DieCloud-5.2.0-windows-arm64.zip) |

На **Mac** откройте DMG и перетащите приложение в «Программы». У локального образа 5.2.0 подпись ad-hoc: это не подпись Developer ID, и образ не нотариализован Apple. Если macOS блокирует запуск, не отключайте Gatekeeper. [О подписи и распространении](docs/macos-distribution.md).

На **Windows** выберите файл для своей архитектуры. ZIP распакуйте целиком и запустите `DieCloud.exe` из распакованной папки. В пакет включена .NET, но нужен установленный [Microsoft Edge WebView2 Evergreen Runtime](https://developer.microsoft.com/microsoft-edge/webview2/#download). Нативный запуск и обновление на Windows ещё не проверены.

<a id="interface"></a>

### Интерфейс 5.2

- **Пульт плеера.** Нажмите <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>P</kbd> на Mac или <kbd>Ctrl</kbd> + <kbd>Shift</kbd> + <kbd>P</kbd> на Windows. В пульте видны текущий трек и позиция; там же можно найти команду или перемотать на 10 секунд, если источник поддерживает перемотку.
- **Свой звук.** Вкладка «Звук» объединяет десять полос эквалайзера, пресеты и нормализацию громкости. Обработка работает, когда поток доступен для Web Audio.
- **Одни и те же настройки на обеих системах.** Приветствие, панель управления, настройки и ошибки используют одну локальную оболочку со шрифтом Onest. Светлая, тёмная и системная темы меняют её целиком; кнопки системного окна остаются родными для каждой ОС.
- **VPN по выбору.** Свои серверы можно искать и выбирать в настройках. Ключи и серверы не входят в комплект. При сбое защищённого маршрута приложение не переходит незаметно на прямое соединение.

<details>
<summary><b>Посмотреть пульт и эквалайзер</b></summary>

| Пульт плеера | Вкладка «Звук» |
| :--- | :--- |
| ![Открытый пульт с текущим тестовым треком и поиском команд.](docs/screenshots/player-desk-macos.png) | ![Панель звука с десятиполосным эквалайзером и пресетами.](docs/screenshots/sound-macos.png) |

Снимки сделаны в нативном WKWebView на Mac с локальными тестовыми данными, без входа в аккаунт SoundCloud.

</details>

<a id="build"></a>

### Собрать из исходников

Выполняйте команды **из корня проекта**.

**macOS.** Нужны Xcode или Command Line Tools с macOS SDK 14+, Python 3 и доступ к закреплённым зависимостям. Команда соберёт универсальный образ и покажет его в Finder:

```sh
/bin/zsh package-dmg.sh --reveal
```

Результат: `build/DieCloud-5.2.0-macos-universal.dmg`.

**Windows.** Нужны PowerShell 7, .NET 10 SDK, Python 3.10+ и Inno Setup 6.3+. Выполните строку для нужной архитектуры:

```powershell
.\windows\build.ps1 -Runtime win-x64
.\windows\build.ps1 -Runtime win-arm64
```

Результат: `windows/build/<runtime>/artifacts/`. [Инструкция для Windows](windows/README.md).

**Подготовить выпуск.** После сборки всех пяти пакетов запустите команду без аргументов: она проверит комплект локально, без обращения к GitHub. Если вы распаковали ZIP исходников без Git, поместите пять готовых пакетов и SHA256SUMS.txt в папку `packages/` рядом с README либо передайте `--assets-dir` с путём к готовому набору.

```sh
zsh 'scripts/Опубликовать обновление.command'
```

Режим `--stage` собирает проверенные файлы в локальную папку. Черновик GitHub создаётся только по отдельной явной команде из настоящего Git-checkout с существующим тегом; скрипт не делает commit, не создаёт тег, не отправляет ветку и не публикует релиз. [Подготовка пакетов и черновика](docs/github-release.md).

<a id="checks"></a>

### Что проверено

| Уровень | Результат |
| :--- | :--- |
| Оболочка и плеер | **48 из 48** офлайн-проверок прошли. [Сравнение пульта](docs/screenshots/player-engine-comparison.png): Chromium, Playwright WebKit и нативный WKWebView показывают одно тестовое состояние. Chromium здесь не заменяет Windows. |
| macOS | На Mac с Apple Silicon запущено нативное приложение, проверены управление, сохранение настроек и плеер с локальным аудио. В DMG проверены подпись, версия и обе архитектуры. На Intel запуск не проверялся. |
| Windows | Собраны Setup и ZIP для x64 и ARM64. Прошли **175 контрактных проверок**, но установка, обновление и нативное окно WPF/WebView2 на реальной Windows ещё не проверены. |

[Отчёт и воспроизводимые проверки](docs/QA-5.2.md) · [Что изменилось в 5.2](RELEASE_NOTES.md) · [История версий](CHANGELOG.md)

### О проекте

macOS использует Swift, AppKit и WKWebView; Windows использует WPF и WebView2. Общая [оболочка](docs/shell-contract.md) загружается локально и отделена от страницы SoundCloud. Electron не используется.

Проект **siemens** ([siemens33](https://github.com/siemens33)). Шрифт Onest распространяется по [SIL Open Font License 1.1](ui/fonts/OFL.txt), Xray-core по MPL 2.0. [Лицензии и уведомления](THIRD_PARTY_NOTICES.md) · [FAQ](FAQ.md) · [Сообщить о проблеме](https://github.com/siemens33/DieCloud-MacOS/issues/new)
