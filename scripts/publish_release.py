"""Verify local DieCloud packages, stage them, or explicitly create a GitHub draft.

Default mode has no GitHub/network operations. No mode creates tags, commits,
pushes source, overwrites release assets or publishes a public release.
"""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import BadZipFile

from check_version import ROOT, version_at
from prepare_macos_release import validate_input
from release_assets import digest, require_package, verify_portable

class ReleaseError(RuntimeError):
    pass


def run(args: list[str], root: Path, label: str, *, timeout: int = 180) -> str:
    """Never emit raw Git/GitHub output on an error (may contain credentials)."""
    try:
        proc = subprocess.run(args, cwd=root, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True, encoding="utf-8", errors="replace", check=False,
                              timeout=timeout, env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GH_PROMPT_DISABLED": "1"})
    except subprocess.TimeoutExpired as exc:
        raise ReleaseError(f"{label}: превышено время ожидания.") from exc
    except OSError as exc:
        raise ReleaseError(f"{label}: команда недоступна.") from exc
    if proc.returncode:
        raise ReleaseError(f"{label}: ошибка (код {proc.returncode}).")
    return proc.stdout


def repo_from_origin(origin: str) -> str:
    # Do not accept credentials, URL parameters, lookalike domains or custom hosts.
    match = re.fullmatch(r"(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)"
                         r"([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9_.-]+?)(?:\.git)?/?",
                         origin.strip())
    if not match or match[2] in {".", ".."}:
        raise ReleaseError("origin должен быть обычной HTTPS/SSH-ссылкой на github.com без учётных данных.")
    return f"{match[1]}/{match[2]}"


def configured_repo(root: Path) -> str:
    """The exported source still contains the product's authorized update target."""
    info = plistlib.loads((root / "Info.plist").read_bytes())
    owner = info.get("DieCloudeGitHubOwner", "")
    repo = info.get("DieCloudeGitHubRepository", "")
    if not isinstance(owner, str) or not isinstance(repo, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}", owner) or not re.fullmatch(r"[A-Za-z0-9_.-]+", repo) or repo in {".", ".."}:
        raise ReleaseError("Укажите допустимые GitHub owner/repository в Info.plist.")
    return f"{owner}/{repo}"


def expected_repo(root: Path) -> str:
    """Mandatory before a remote action, not before offline package checking."""
    expected = configured_repo(root)
    try:
        origin = run(["git", "config", "--get", "remote.origin.url"], root, "Чтение origin в Git-репозитории")
    except ReleaseError as exc:
        raise ReleaseError("У этого checkout нет доступного origin. Используйте исходный Git-репозиторий проекта; "
                           "скрипт не настраивает remote автоматически.") from exc
    actual = repo_from_origin(origin)
    if actual.casefold() != expected.casefold():
        raise ReleaseError("origin не соответствует репозиторию обновлений в Info.plist. Ничего не изменено.")
    return expected


def checkout_snapshot(root: Path) -> tuple[str, bool] | None:
    marker = root / ".git"
    if not marker.exists() and not marker.is_symlink():
        return None   # Ordinary source ZIP (including one nested in another repo).
    top = Path(run(["git", "rev-parse", "--show-toplevel"], root, "Корень Git")).resolve()
    if top != root.resolve():
        raise ReleaseError("Корень Git не совпадает с папкой DieCloud. Используйте исходный checkout.")
    head = run(["git", "rev-parse", "HEAD"], root, "Текущий коммит").strip().lower()
    dirty = bool(run(["git", "status", "--porcelain"], root, "Состояние Git"))
    return head, dirty


def names(version: str) -> tuple[str, ...]:
    return (f"DieCloud-{version}-macos-universal.dmg",
            f"DieCloud-{version}-Setup-x64.exe", f"DieCloud-{version}-windows-x64.zip",
            f"DieCloud-{version}-Setup-arm64.exe", f"DieCloud-{version}-windows-arm64.zip")


def package_paths(root: Path, version: str, flat: Path | None) -> list[Path]:
    result = []
    missing = []
    for name in names(version):
        if flat is not None:
            src = flat / name
        elif name.endswith(".dmg"):
            src = root / "build" / name
        else:
            arch = "arm64" if name.endswith(("-arm64.exe", "-arm64.zip")) else "x64"
            src = root / "windows" / "build" / f"win-{arch}" / "artifacts" / name
        if not src.is_file() or src.is_symlink() or src.stat().st_size == 0:
            missing.append(name)
        result.append(src)
    if missing:
        label = str(flat) if flat is not None else "build/ и windows/build/<runtime>/artifacts/"
        raise ReleaseError(f"В {label} отсутствуют корректные пакеты: {', '.join(missing)}.")
    return result


def locate_packages(root: Path, version: str, explicit: Path | None) -> tuple[Path | None, list[Path]]:
    if explicit is not None:
        flat = explicit.expanduser().resolve()
        return flat, package_paths(root, version, flat)
    try:
        # A complete freshly built set always takes priority.
        return None, package_paths(root, version, None)
    except ReleaseError as build_error:
        flat = root / "packages"
        if flat.is_dir() and not flat.is_symlink():
            try:
                return flat, package_paths(root, version, flat)
            except ReleaseError as flat_error:
                raise ReleaseError(f"{build_error} {flat_error} "
                                   "Передайте --assets-dir '/путь/к/packages' с полным набором этой версии.") from None
        raise ReleaseError(f"{build_error} Распакованный архив исходников не содержит установщиков. "
                           "Поместите пять готовых пакетов и SHA256SUMS.txt в папку packages/ рядом с README.md "
                           "или запустите команду с --assets-dir '/путь/к/packages'.") from None


def verify_existing_manifest(folder: Path, files: list[Path]) -> None:
    manifest = folder / "SHA256SUMS.txt"
    if manifest.is_symlink():
        raise ReleaseError("Небезопасный SHA256SUMS.txt.")
    if not manifest.exists():
        return
    if not manifest.is_file():
        raise ReleaseError("Небезопасный SHA256SUMS.txt.")
    records = {}
    for line in manifest.read_text(encoding="ascii").splitlines():
        m = re.fullmatch(r"([0-9A-Fa-f]{64})  ([A-Za-z0-9_.-]+)", line)
        if not m or m[2] in records:
            raise ReleaseError("Некорректный или дублированный SHA256SUMS.txt.")
        records[m[2]] = m[1].lower()
    wanted = {p.name for p in files}
    if set(records) != wanted:
        raise ReleaseError("SHA256SUMS.txt не соответствует пяти пакетам этой версии.")
    for p in files:
        if digest(p) != records[p.name]:
            raise ReleaseError(f"SHA-256 не совпадает: {p.name}")


def setup_version(path: Path) -> tuple[int, int, int, int]:
    """Read VS_FIXEDFILEINFO from the PE resource section, never execute a setup."""
    key = "VS_VERSION_INFO\0".encode("utf-16le")
    with path.open("rb") as stream:
        dos = stream.read(64)
        if len(dos) != 64 or dos[:2] != b"MZ":
            raise ValueError(f"{path.name}: отсутствует заголовок MZ")
        pe_offset = struct.unpack_from("<I", dos, 60)[0]
        if not 64 <= pe_offset <= 1024 * 1024:
            raise ValueError(f"{path.name}: неправильный PE offset")
        stream.seek(pe_offset)
        pe = stream.read(24)
        if len(pe) != 24 or pe[:4] != b"PE\0\0":
            raise ValueError(f"{path.name}: отсутствует PE")
        machine, section_count = struct.unpack_from("<HH", pe, 4)
        optional_size = struct.unpack_from("<H", pe, 20)[0]
        if machine not in {0x14C, 0x8664, 0xAA64} or not 1 <= section_count <= 96:
            raise ValueError(f"{path.name}: неожиданный PE")
        optional = stream.read(optional_size)
        if len(optional) < 112:
            raise ValueError(f"{path.name}: отсутствует PE optional header")
        magic = struct.unpack_from("<H", optional)[0]
        dd = {0x10B: 96, 0x20B: 112}.get(magic)
        if dd is None or dd + 24 > len(optional):
            raise ValueError(f"{path.name}: неизвестный PE optional header")
        rva, resource_size = struct.unpack_from("<II", optional, dd + 16)
        sections = stream.read(40 * section_count)
        if len(sections) != 40 * section_count or not 1 <= resource_size <= 16 * 1024 * 1024:
            raise ValueError(f"{path.name}: некорректные ресурсы PE")
        for i in range(section_count):
            _, start, raw_size, raw_start = struct.unpack_from("<IIII", sections, i * 40 + 8)
            if start <= rva < start + raw_size and rva - start + resource_size <= raw_size:
                stream.seek(raw_start + rva - start)
                resource = stream.read(resource_size)
                break
        else:
            raise ValueError(f"{path.name}: не найдена секция ресурсов PE")
    if len(resource) != resource_size:
        raise ValueError(f"{path.name}: обрезанная секция ресурсов PE")
    versions = set()
    positions = []
    pos = resource.find(key)
    while pos != -1:
        positions.append(pos)
        pos = resource.find(key, pos + len(key))
    for pos in positions:
        if pos < 6:
            continue
        length, value_size, value_type = struct.unpack_from("<HHH", resource, pos - 6)
        start = (pos + len(key) + 3) & ~3
        if value_type != 0 or value_size < 52 or start + 52 > min(len(resource), pos - 6 + length):
            continue
        signature, _, ms, ls = struct.unpack_from("<IIII", resource, start)
        if signature == 0xFEEF04BD:
            versions.add((ms >> 16, ms & 0xFFFF, ls >> 16, ls & 0xFFFF))
    if len(versions) != 1:
        raise ValueError(f"{path.name}: отсутствует однозначный VS_FIXEDFILEINFO")
    return versions.pop()


def verify_setup(path: Path, version: str) -> None:
    expected = (*map(int, version.split(".")), 0)
    if setup_version(path) != expected:
        raise ReleaseError(f"Установщик {path.name} содержит другую версию.")


def verify_macos(root: Path, dmg: Path, temp: Path) -> None:
    if sys.platform != "darwin":
        raise ReleaseError("Для проверки универсального DMG нужен macOS.")
    mount = temp / "verify-mount"
    mount.mkdir()
    run(["/usr/bin/hdiutil", "verify", str(dmg)], root, "Проверка CRC DMG")
    # Use a private path; never open a Finder window or install the application.
    attached = False
    try:
        run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
             "-mountpoint", str(mount), str(dmg)], root, "Монтирование DMG только для чтения")
        attached = True
        app = mount / "DieCloud.app"
        validate_input(root, app)
        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], root, "Подпись DieCloud.app")
        for arch in ("arm64", "x86_64"):
            run(["/usr/bin/lipo", str(app / "Contents/MacOS/DieCloud"), "-verify_arch", arch], root, f"Архитектура Mac {arch}")
            run(["/usr/bin/lipo", str(app / f"Contents/Resources/xray-{arch}"), "-verify_arch", arch], root, f"Архитектура Xray {arch}")
        symlink = mount / "Программы"
        if not symlink.is_symlink() or os.readlink(symlink) != "/Applications":
            raise ReleaseError("В DMG отсутствует ожидаемая ссылка на Applications.")
    finally:
        if attached or os.path.ismount(mount):
            # If detach fails, the caller leaves the private directory alone.
            run(["/usr/bin/hdiutil", "detach", str(mount)], root, "Отключение проверенного DMG")


def verify_packages(root: Path, folder: Path, version: str, temp: Path) -> list[Path]:
    files = [folder / n for n in names(version)]
    for p in files:
        require_package(p)
    verify_macos(root, files[0], temp)
    print("OK: Mac universal DMG, подпись, версия и обе архитектуры.", flush=True)
    source = (root / "resources/theme-engine.js").read_bytes()
    for runtime, setup, portable in (("win-x64", files[1], files[2]), ("win-arm64", files[3], files[4])):
        verify_setup(setup, version)
        verify_portable(runtime, portable, source)
        print(f"OK: {runtime}, версия установщика, CRC ZIP, архитектура и канонические ресурсы.", flush=True)
    return files


def remote_tag_commit(output: str, tag: str) -> str:
    rows = {}
    for line in output.splitlines():
        fields = line.split()
        if len(fields) != 2 or not re.fullmatch(r"[a-fA-F0-9]{40,64}", fields[0]):
            raise ReleaseError("Некорректный ответ Git о существующем теге.")
        if fields[1] in rows:
            raise ReleaseError("Git вернул дублированную ссылку тега.")
        rows[fields[1]] = fields[0].lower()
    ref = f"refs/tags/{tag}"
    if ref not in rows:
        raise ReleaseError(f"Тег {tag} отсутствует на origin. Скрипт не создаёт и не отправляет теги.")
    return rows.get(ref + "^{}", rows[ref])


def remote_draft_preflight(root: Path, repo: str, tag: str, head: str) -> None:
    try:
        local = run(["git", "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}"], root, f"Локальный тег {tag}").strip().lower()
    except ReleaseError as exc:
        raise ReleaseError(f"Локальный тег {tag} не найден или недоступен. Проверьте текущий коммит и подготовьте тег отдельно "
                           "(docs/github-release.md). Тег не создавался автоматически.") from exc
    if local != head:
        raise ReleaseError(f"Локальный тег {tag} не указывает на текущий коммит.")
    try:
        remote = run(["git", "ls-remote", "--exit-code", "origin", f"refs/tags/{tag}",
                      f"refs/tags/{tag}^{{}}"], root, f"Проверка тега {tag} на origin")
    except ReleaseError as exc:
        raise ReleaseError(f"Не удалось подтвердить существующий тег {tag} на origin. Проверьте сеть и отправку именно этого "
                           "проверенного тега; скрипт ничего не отправляет самостоятельно.") from exc
    if remote_tag_commit(remote, tag) != head:
        raise ReleaseError(f"Тег {tag} на origin не соответствует текущему коммиту.")
    run(["gh", "auth", "status", "--hostname", "github.com"], root, "Авторизация GitHub CLI")
    # A failed API call is not interpreted as a missing release. Includes drafts.
    tags = run(["gh", "api", "--hostname", "github.com", "--paginate",
                f"repos/{repo}/releases?per_page=100", "--jq", ".[].tag_name"],
               root, "Проверка существующих GitHub releases")
    if tag in tags.splitlines():
        raise ReleaseError(f"Релиз или черновик {tag} уже существует. Ничего не перезаписывается.")


def draft_command(repo: str, tag: str, files: list[Path], manifest: Path, notes: Path) -> list[str]:
    return ["gh", "release", "create", tag, *map(str, files), str(manifest),
            "--repo", repo, "--verify-tag", "--draft", "--prerelease",
            "--title", f"DieCloud {tag[1:]} — тестовый черновик", "--notes-file", str(notes)]


def create_draft(root: Path, repo: str, tag: str, files: list[Path], manifest: Path, notes: Path) -> None:
    try:
        run(draft_command(repo, tag, files, manifest, notes), root, "Создание черновика и загрузка пяти пакетов", timeout=1800)
    except ReleaseError as exc:
        raise ReleaseError("Создание могло прерваться после сохранения части файлов. Проверьте раздел Releases вручную; не повторяйте загрузку вслепую.") from exc
    try:
        result = json.loads(run(["gh", "release", "view", tag, "--repo", repo,
                                 "--json", "tagName,isDraft,assets,url"], root, "Проверка созданного черновика"))
        expected = {p.name: p.stat().st_size for p in [*files, manifest]}
        observed = {asset["name"]: asset["size"] for asset in result["assets"]}
        if result["tagName"] != tag or result["isDraft"] is not True or observed != expected:
            raise ReleaseError("Состав созданного черновика не подтверждён.")
        # GitHub CLI may expose digests for newer uploads; verify any that are present.
        by_name = {p.name: p for p in [*files, manifest]}
        for asset in result["assets"]:
            checksum = asset.get("digest")
            if checksum and checksum != "sha256:" + digest(by_name[asset["name"]]):
                raise ReleaseError("Контрольная сумма загруженного файла отличается.")
    except (ReleaseError, ValueError, KeyError, TypeError) as exc:
        raise ReleaseError("Созданный черновик требует ручной проверки в Releases. Не публикуйте и не повторяйте загрузку вслепую.") from exc
    print(f"Черновик {tag} создан, состав и размеры файлов подтверждены: https://github.com/{repo}/releases")
    print("Он не опубликован. Публичный выпуск выполняется отдельно после проверки Windows и нотариализации macOS.")


def execute(root: Path, args: argparse.Namespace) -> None:
    version = version_at(root)
    tag = "v" + version
    repo = configured_repo(root)
    snapshot = checkout_snapshot(root)
    if snapshot is None:
        print(f"DieCloud {version} · цель обновления {repo} (из Info.plist) · архив без .git", flush=True)
        print("Локальная проверка и подготовка доступны без Git; отправка черновика требует исходный Git-checkout.", flush=True)
    else:
        head, dirty = snapshot
        print(f"DieCloud {version} · {repo} · HEAD {head[:12]}" + (" (есть незакоммиченные изменения)" if dirty else ""), flush=True)
    if args.draft:
        if snapshot is None:
            raise ReleaseError("Эта папка — экспорт исходников без .git. Для черновика перейдите в исходный Git-checkout проекта; "
                               "используйте --assets-dir с проверенными пакетами из папки экспорта. "
                               "Скрипт не выполняет git init и не меняет origin.")
        if dirty:
            raise ReleaseError("Для GitHub-черновика нужна чистая рабочая копия.")
        if args.confirm_tag != tag:
            raise ReleaseError(f"Для явного создания черновика добавьте --confirm-tag {tag}.")
        repo = expected_repo(root)
    elif args.confirm_tag:
        raise ReleaseError("--confirm-tag используется только вместе с --draft.")
    flat, original = locate_packages(root, version, args.assets_dir)
    print("Пакеты: " + (str(flat) if flat is not None else "build/ и windows/build/<runtime>/artifacts/"), flush=True)
    if flat:
        verify_existing_manifest(flat, original)
    temp = Path(tempfile.mkdtemp(prefix="diecloud-github-release-"))
    try:
        folder = temp / "assets"
        folder.mkdir()
        # Verify the private copies that will be staged/uploaded, not changing live build outputs.
        for p in original:
            shutil.copyfile(p, folder / p.name)
        files = verify_packages(root, folder, version, temp)
        if flat:
            verify_existing_manifest(flat, files)
        manifest = folder / "SHA256SUMS.txt"
        manifest.write_text("".join(f"{digest(p)}  {p.name}\n" for p in sorted(files)), encoding="ascii")
        print(manifest.read_text(encoding="ascii"), end="")
        notes = temp / "RELEASE_NOTES.md"
        notes.write_text("> Тестовый черновик. DMG ad-hoc, не нотариализован; нативная проверка Windows не завершена. "
                         "Не публикуйте эти файлы как стабильный релиз без финальных проверок.\n\n"
                         + (root / "RELEASE_NOTES.md").read_text(encoding="utf-8"), encoding="utf-8")
        if args.stage:
            build = root / "build"
            if build.is_symlink():
                raise ReleaseError("build не должен быть символической ссылкой.")
            build.mkdir(exist_ok=True)
            out = Path(tempfile.mkdtemp(prefix=f"github-release-{tag}-", dir=build))
            try:
                for p in [*files, notes, manifest]:
                    shutil.copyfile(p, out / p.name)
                verify_existing_manifest(out, [out / p.name for p in files])
            except (OSError, ValueError, ReleaseError):
                shutil.rmtree(out)
                raise
            print(f"Локальные пакеты и SHA256SUMS.txt подготовлены: {out}")
            print("GitHub не изменён.")
        elif args.draft:
            # Recheck just before the first remote command. Do not send a stale
            # package set if the checkout/config changed during verification.
            if (run(["git", "rev-parse", "HEAD"], root, "Повторная проверка коммита").strip().lower() != head
                    or run(["git", "status", "--porcelain"], root, "Повторная проверка Git").strip()
                    or expected_repo(root) != repo):
                raise ReleaseError("Рабочая копия или origin изменились во время проверки.")
            remote_draft_preflight(root, repo, tag, head)
            create_draft(root, repo, tag, files, manifest, notes)
        else:
            print("Локальная проверка завершена. GitHub не изменён, сеть не использовалась.")
            print("Сохранить набор: /bin/zsh 'scripts/Опубликовать обновление.command' --stage")
            if snapshot is None:
                print("Для GitHub откройте исходный checkout (не ZIP) и передайте этой же команде --assets-dir с указанной папкой пакетов.")
                print(f"После отдельной подготовки существующего тега {tag}: --draft --confirm-tag {tag}. Подробности: docs/github-release.md.")
            else:
                print(f"Создать только неопубликованный черновик (тег должен уже существовать): /bin/zsh 'scripts/Опубликовать обновление.command' --draft --confirm-tag {tag}")
    finally:
        # Never recursively remove a still-mounted volume if hdiutil detach failed.
        if os.path.ismount(temp / "verify-mount"):
            print(f"Образ остался смонтированным; отключите его штатно. Временная папка сохранена: {temp}", file=sys.stderr)
        else:
            shutil.rmtree(temp)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--dry-run", action="store_true", help="Только локальная проверка (по умолчанию)")
    modes.add_argument("--stage", action="store_true", help="Сохранить отдельную копию проверенного набора")
    modes.add_argument("--draft", action="store_true", help="Создать только неопубликованный черновик GitHub")
    parser.add_argument("--confirm-tag", help="Точный тег для явного создания черновика")
    parser.add_argument("--assets-dir", type=Path, help="Папка с пятью готовыми пакетами и необязательным SHA256SUMS.txt")
    args = parser.parse_args()
    try:
        execute(ROOT, args)
    except (ReleaseError, ValueError, OSError, BadZipFile, struct.error) as exc:
        print(f"Проверка/подготовка остановлена: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
