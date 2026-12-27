# Developer ID и нотариализация macOS

Обычные `build.sh`, `package-dmg.sh` и CI продолжают делать тестовую ad-hoc сборку. Ни один из них не подписывает её личным сертификатом, не отправляет в Apple и не выпускает публичный релиз. Не публикуйте тестовый черновик CI: он намеренно помечен как prerelease, а его DMG остаётся ad-hoc. Перед отдельным решением о публикации владелец должен заменить тестовый DMG проверенным файлом с прикреплённым нотариальным билетом и пересоздать контрольные суммы. Ниже отдельная процедура для владельца выпуска. Она ещё не выполнена на настоящем сертификате.

## 1. Подготовить подписанный образ

Используйте проверенную сборку `build/DieCloud.app` из отдельной чистой рабочей копии и сертификат **Developer ID Application**, доступный в Связке ключей на Mac. Не используйте Apple Development или Developer ID Installer. Не передавайте приватный ключ, пароль, Apple ID или токен в чат, репозиторий, CI или параметры команд. Для последующей нотариализации нужен заранее настроенный локальный профиль `notarytool` в Связке ключей. См. [подпись для распространения](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/) и [нотариализацию](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/).

```sh
python3 -B scripts/prepare_macos_release.py
```

Без параметров скрипт показывает план и ничего не меняет. Когда владелец одобрил подпись **конкретной сборки**, подставьте её точный тег и полное имя сертификата:

```sh
python3 -B scripts/prepare_macos_release.py \
  --sign --tag vMAJOR.MINOR.PATCH \
  --identity 'Developer ID Application: YOUR_NAME (ABCDE12345)'
```

Скрипт отклоняет несогласованную версию, неподходящий сертификат, неожиданные файлы или ссылки в .app и несовпадающие ресурсы. Он подписывает временную копию: два Xray-бинарника, затем приложение, затем образ UDZO. Для исполняемого кода включены Hardened Runtime и защищённая временная метка; для образа используются отдельный идентификатор подписи и временная метка. Проверяются обе архитектуры, подпись Apple Developer ID Application нужной команды и целостность DMG. Для защищённой временной метки codesign обращается к службе Apple. Отправки сборки на нотариализацию на этом шаге нет.

Успешный результат — новый каталог `build/DieCloud-…-signed-…/` с `DieCloud-<версия>-macos-universal.dmg`. Обычный тестовый образ и исходный .app не перезаписываются. Этот кандидат **подписан, но не нотариализован**.

## 2. Отдельно отправить Apple после разрешения

Выполняйте этот шаг только после разрешения владельца отправить **именно проверенный подписанный DMG** сервису Apple. Пример блоком для отдельной оболочки на Mac: подставьте путь, выведенный первым шагом, и имя существующего локального профиля. Команды не показывают данные профиля и не меняют исходный подписанный образ. Не включайте трассировку оболочки.

```sh
(
  set -eu
  umask 077
  signed_dmg='/absolute/path/to/DieCloud-5.2.3-macos-universal.dmg'
  profile='diecloud-notary'
  test -f "$signed_dmg"
  test ! -L "$signed_dmg"
  checkout="$(pwd -P)"
  version="$(python3 -B "$checkout/scripts/check_version.py")"
  filename="DieCloud-$version-macos-universal.dmg"
  test "$(basename "$signed_dmg")" = "$filename"
  signed_dir="$(cd "$(dirname "$signed_dmg")" && pwd -P)"
  test "$(dirname "$signed_dir")" = "$checkout/build"
  case "$(basename "$signed_dir")" in DieCloud-*-signed-*) ;; *) exit 1;; esac

  work="$(mktemp -d "$checkout/build/.notary-review.XXXXXX")"
  image="$work/$filename"
  cp -p "$signed_dmg" "$image"
  codesign --verify --strict -R '=anchor apple generic and identifier "local.diecloude.native.distribution-dmg" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$image"
  xcrun notarytool submit "$image" --keychain-profile "$profile" \
    --wait --output-format json > "$work/notary-result.json"
  python3 -B scripts/prepare_macos_release.py --check-notary-result "$work/notary-result.json"

  xcrun stapler staple "$image"
  xcrun stapler validate "$image"
  codesign --verify --strict "$image"
  hdiutil verify "$image"
  spctl --assess --type open --context context:primary-signature --verbose "$image"

  output="$(mktemp -d "$PWD/build/DieCloud-notarized.XXXXXX")"
  mv "$image" "$output/$filename"
  (cd "$output" && shasum -a 256 "$filename" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
  printf 'Notarized DMG: %s\n' "$output/$filename"
)
```

При ошибке или статусе кроме `Accepted` не прикрепляйте билет и не раздавайте кандидат. Если Apple уже приняла отправку, но ожидание прервалось, проверьте её статус по идентификатору в локальном журнале или истории `notarytool`, а не запускайте отправку повторно вслепую. Сохранённый ответ не заменяет проверку билета. После stapling байты меняются, поэтому хэш рассчитывается в конце.

## 3. Проверить установку до публикации

Откройте окончательный DMG на чистой системе с обычным Gatekeeper и проверьте перенос приложения в «Программы» и первый запуск на Apple Silicon и Intel. Дополнительно проверьте `codesign --verify --deep --strict` для установленного приложения и его системную оценку `spctl --assess --type exec --verbose`. Пройдите обновление с предыдущей версии и убедитесь, что не нужен скрипт обхода системных проверок. При проблеме остановите выпуск; не меняйте политику безопасности macOS. Публикация остаётся отдельным действием.

Команды проверки и формат контейнера: [Packaging Mac software for distribution](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution), [TN2206: macOS Code Signing In Depth](https://developer.apple.com/library/archive/technotes/tn2206/_index.html) и [TN3127: Inside Code Signing: Requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements).
