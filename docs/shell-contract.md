# DieCloud 5.2.0 • контракт интерфейса

Два локальных представления используют один самодостаточный файл `resources/shell.html` с внедрёнными стилями, шрифтом и скриптом. На macOS он лежит в Resources. На Windows — EmbeddedResource с LogicalName DieCloud.resources.shell.html. Сборка файла через `python3 scripts/build_shell.py`. Верхняя панель загружается при запуске. Второе представление — при первом открытии. Не подключать эти обработчики к странице SoundCloud. Только локальный документ, запрещены переходы, дочерние окна и сеть, входящие команды проверяются на стороне хоста.

Окно 1280×820, минимум 760×500. Высота заголовка 52. Отступ верхнего HTML слева 96 для кнопок macOS, справа 136 для кнопок Windows, вторая сторона остаётся местом для захвата окна. Фон #111318 (тёмный), #f7f8fa (светлый), нижний разделитель 1px #282b32 / #e3e5ea. Хост отвечает за перетаскивание и системные кнопки, по возможности также обработать drag через сообщения. При открытии панель настроек занимает место справа, ширина min(420, max(304, ширина * 0.30 + 84)). Приветствие и ошибка занимают всю область под заголовком. Встроенный VPN — вкладка настроек.

JS вызывает `window.webkit.messageHandlers.diecloud.postMessage(message)` либо `window.chrome.webview.postMessage(message)`. Всегда объект. Первое сообщение `{action:"ready"}`. Нативная сторона отвечает вызовом `window.DieCloud.render(state)` через сериализатор JSON, передаёт актуальное состояние повторно при изменениях (можно частичные объекты верхнего уровня). Имена полей одинаковы на обеих системах.

```json
{
  "view":"toolbar",
  "version":"5.2.0",
  "title":"",
  "canBack":false, "canForward":false, "loading":false,
  "panelOpen":false, "engineError":false,
  "settings":{
    "appearance":"system", "accent":"mono", "accentHex":"#488AFF",
    "modernDesign":true, "theme":true, "roundedCards":true, "artworkHover":true,
    "adBlock":true, "focus":false, "discordRPC":false, "discordClientID":"",
    "equalizerEnabled":false, "equalizerNormalization":false,
    "equalizerBands":[0,0,0,0,0,0,0,0,0,0]
  },
  "vpn":{
    "connected":false, "busy":false, "autoConnect":false, "hasKey":false,
    "status":"", "selected":0,
    "servers":[{"name":"Имя","scheme":"vless","ping":null}]
  },
  "error":"", "canBypass":false
}
```

- view = toolbar / settings / vpn / welcome / error. Для открытия VPN из тулбара отправить view=vpn, при повторном render с тем же view вкладка останется прежней. Для явного перехода использовать `window.DieCloud.open('vpn')`. Главные вкладки интерфейса appearance, sound, services, vpn.
- vpn.selected — индекс, при отсутствии −1. ping в мс или null, ≥9999 тайм-аут. Ключ подписки и адреса серверов никогда не отправляются в HTML. discordClientID — только пользовательский ID, пустой означает стандартный.
- Команды без параметров `{action:"…"}` — back, forward, home, reload, commands, toggleAdBlock, settings (переключить), vpn (показать настройки VPN), close (закрыть настройки), resetDesign, updates, welcomeDone, retry, bypass (явно разрешить прямое соединение), vpnPing, vpnDisconnect, drag, maximize.
- Изменение `{action:"set",key:"…",value:…}` — только ключи settings из схемы кроме accentHex, плюс vpnAutoConnect. Эквалайзер передаёт весь массив 10 чисел ±12, шаг 0.5. Настройки сохраняет нативный хост. Пресеты выдает интерфейс.
- `{action:"vpnImport",value:"…"}` — новая подписка или пустая строка для обновления сохранённой. `{action:"vpnConnect",index:0}` — индекс в текущем списке. Дополнительно `window.DieCloud.notify("Текст", "error")` или `window.DieCloud.notify("Текст")` — статус.
- Системные шорткаты сохраняются. Esc на панели посылает close, на приветствии welcomeDone. После открытия и по F6 фокус ставится через `window.DieCloud.focus()`. По закрытии возвращается на кнопку настроек либо в плеер.
