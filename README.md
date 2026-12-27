<div align="center"><img src="resources/DieCloudeIcon.png" alt="" width="68">

## DieCloud 5.2.2 для macOS и Windows

**SoundCloud в отдельном окне. Плеер, эквалайзер и единый интерфейс.**

![DieCloud 5.2.2](https://img.shields.io/badge/DieCloud-5.2.2-c86648?style=flat-square) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-525963?style=flat-square) ![Windows x64 и ARM64](https://img.shields.io/badge/Windows-x64%20%2F%20ARM64-525963?style=flat-square)

[Скачать](#download) · [Интерфейс](#interface) · [Собрать из исходников](#build) · [Проверки](#checks)

</div>

![Заставка первого запуска: знак DieCloud и элементы управления просмотром.](docs/screenshots/first-launch-5.2.1.jpg)

<a id="download"></a>

### Скачать

[**Последний публичный выпуск**](https://github.com/siemens33/DieCloud-MacOS/releases/latest) · [все версии](https://github.com/siemens33/DieCloud-MacOS/releases).

| Система | Файл в релизе 5.2.2 | Без установки |
| :--- | :--- | :--- |
| macOS 14+ · Apple Silicon и Intel | `DieCloud-5.2.2-macos-universal.dmg` | — |
| Windows · x64 | `DieCloud-5.2.2-Setup-x64.exe` | `DieCloud-5.2.2-windows-x64.zip` |
| Windows · ARM64 | `DieCloud-5.2.2-Setup-arm64.exe` | `DieCloud-5.2.2-windows-arm64.zip` |

На **Mac** откройте DMG и перетащите приложение в «Программы». Локальная сборка по умолчанию использует подпись ad-hoc, а не Developer ID. Если macOS блокирует запуск, не отключайте Gatekeeper. [О подписи и распространении](docs/macos-distribution.md).

На **Windows** выберите файл для своей архитектуры. ZIP распакуйте целиком и запустите `DieCloud.exe` из распакованной папки. В пакет включена .NET, но нужен установленный [Microsoft Edge WebView2 Evergreen Runtime](https://developer.microsoft.com/microsoft-edge/webview2/#download). Нативный запуск и обновление на Windows ещё не проверены.

<a id="interface"></a>

### Интерфейс 5.2.2

- **Кинематографическое знакомство.** Короткая оригинальная 3D-заставка с чёрно-серебристым знаком Dc и звуковыми эффектами без музыки теперь доступна и тем, кто не смог увидеть её до обновления. Её можно пропустить, выключить звук или повторно открыть вручную; при системном сокращении движений видео не запускается автоматически.
- **Новое окно обновления.** При появлении нового выпуска DieCloud показывает текущую и доступную версию, заметки и подходящий файл. С версии 5.2.1 можно загрузить пакет прямо в приложении, следить за прогрессом и отменить загрузку. Перед открытием файла проверяются размер и SHA-256; автоматической установки нет. Переход с 5.2.0 на 5.2.1 выполняется через прежнее окно с загрузкой в браузере.
- **Свой звук.** Вкладка «Звук» объединяет десять полос эквалайзера, пресеты и нормализацию громкости. Обработка работает, когда поток доступен для Web Audio. Отдельный нестабильный пульт удалён; обычные элементы плеера SoundCloud и медиаклавиши сохранены.
- **Одни и те же настройки на обеих системах.** Приветствие, панель управления, настройки и ошибки используют одну локальную оболочку со шрифтом Onest. Светлая, тёмная и системная темы меняют её целиком; кнопки системного окна остаются родными для каждой ОС.
- **Discord и фокус.** Для отображения текущего трека в Discord достаточно одного переключателя. Исправлен режим фокуса в плеере SoundCloud.
- **VPN по выбору.** Свои серверы можно искать и выбирать в настройках. Ключи и серверы не входят в комплект. При сбое защищённого маршрута приложение не переходит незаметно на прямое соединение.

<details>
<summary><b>Один переключатель Discord Rich Presence</b></summary>

![Настройка Discord с демонстрационным статусом подключения на локальном тестовом стенде](docs/screenshots/discord-5.2.2.png)

Включите «Статус в Discord» и откройте настольное приложение Discord. DieCloud сам подключается к локальному клиенту. ID и токены вводить не нужно.

</details>

<details>
<summary><b>Посмотреть эквалайзер</b></summary>

![Панель звука с десятиполосным эквалайзером и пресетами.](docs/screenshots/sound-macos.png)

Снимок версии 5.2.0 сделан в нативном WKWebView на Mac с локальными тестовыми данными, без входа в аккаунт SoundCloud.

</details>

<a id="build"></a>

### Собрать из исходников

Выполняйте команды **из корня проекта**.

**macOS.** Нужны Xcode или Command Line Tools с macOS SDK 14+, Python 3 и доступ к закреплённым зависимостям. Команда соберёт универсальный образ и покажет его в Finder:

```sh
/bin/zsh package-dmg.sh --reveal
```

Результат: `build/DieCloud-5.2.2-macos-universal.dmg`.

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

### Проверки

[Проверки 5.2.2](docs/QA-5.2.2.md) · [Проверки предыдущего выпуска 5.2.1](docs/QA-5.2.1.md) · [Что изменилось в 5.2.2](RELEASE_NOTES.md) · [История версий](CHANGELOG.md)

### О проекте

macOS использует Swift, AppKit и WKWebView; Windows использует WPF и WebView2. Общая [оболочка](docs/shell-contract.md) загружается локально и отделена от страницы SoundCloud. Electron не используется.

Проект **siemens** ([siemens33](https://github.com/siemens33)). Шрифт Onest распространяется по [SIL Open Font License 1.1](ui/fonts/OFL.txt), Xray-core по MPL 2.0. [Лицензии и уведомления](THIRD_PARTY_NOTICES.md) · [FAQ](FAQ.md) · [Сообщить о проблеме](https://github.com/siemens33/DieCloud-MacOS/issues/new)
