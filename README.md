# DieCloud

## DieCloud 5.1 для macOS

<div align="center">

<img src="https://raw.githubusercontent.com/siemens33/DieCloud-MacOS/v5.0.3/resources/DieCloudeIcon.png" alt="DieCloud" width="104">

**Нативный плеер SoundCloud для Mac на Swift, AppKit и WebKit.**  
Без Electron. С матовым плеером, гибкой панелью настроек и управлением с клавиатуры.

[**↓ Скачать 5.1 для macOS**](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.1.0/DieCloud-macos-universal.dmg) · [Что нового в 5.1](https://github.com/siemens33/DieCloud-MacOS/releases/tag/v5.1.0) · [Предыдущая 5.0.3](https://github.com/siemens33/DieCloud-MacOS/releases/tag/v5.0.3)

</div>

> [!IMPORTANT]
> **Поддержка Windows неполная.** Выпуск 5.1 содержит только сборку для macOS. Запуск и обновление на Windows 10/11, системные медиаклавиши и масштабирование не прошли полную проверку. Пакеты Windows для 5.1 не опубликованы.

## Что нового в 5.1

| | |
| --- | --- |
| **Интерфейс** | Больше Liquid Glass в верхней части окна и настройках. Нижняя панель плеера осталась матовой. |
| **Окно и настройки** | Окно можно растянуть или развернуть. При открытых настройках оно сжимается до 760 × 500 точек; панель остаётся рядом с контентом. |
| **Управление** | <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>P</kbd> открывают палитру команд. В ней есть поиск, навигация стрелками и запуск через Enter. |
| **Темы и звук** | Светлая, тёмная и системная темы. Десять полос эквалайзера, пресеты и нормализация звука. |

## Скачать и попробовать

1. Скачайте универсальный [DMG для macOS](https://github.com/siemens33/DieCloud-MacOS/releases/download/v5.1.0/DieCloud-macos-universal.dmg).
2. Откройте образ и перетащите **DieCloud.app** в папку **«Программы»**.

Минимальная версия в метаданных: **macOS 14**. Сборка содержит код для Apple Silicon и Intel; запуск и интерфейс проверялись на Apple Silicon. Воспроизведение, паузу, перемотку и эквалайзер проверяли на локальном аудио, не на авторизованной сессии SoundCloud.

> [!NOTE]
> **5.1 — стабильный выпуск в канале обновлений GitHub.** У DMG есть локальная подпись, но нет нотариализации Apple; macOS может заблокировать запуск скачанной копии. Версия 5.0.3 предложит скачать и открыть образ, но не заменит приложение сама.

## О проекте

- **macOS:** Swift, AppKit, системный WKWebView и нативное окно настроек.
- **Windows:** в репозитории есть реализация на WPF со встроенным WebView2, но совместимость и набор функций пока не равны macOS.
- **Аудио:** Web Audio API, 10-полосный эквалайзер и компрессор нормализации. Обработка зависит от доступа Web Audio к звуковому потоку.

[История изменений](./CHANGELOG.md) · [FAQ](./FAQ.md) · [Сторонние компоненты](./THIRD_PARTY_NOTICES.md) · [Сообщить о проблеме](https://github.com/siemens33/DieCloud-MacOS/issues/new)

<sub>DieCloud · by siemens</sub>
