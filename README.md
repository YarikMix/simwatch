# SimWatch

A macOS menu bar monitor for iOS simulators running without a window.

## Current scope

SimWatch is a dependency-free, Russian/English menu bar app for macOS 14 or
later on Apple Silicon. It passively checks the current user's iOS simulator
processes every 15 seconds and after waking. It does not launch developer
tools, read simulator data on external drives, request Screen Recording or
Accessibility access, or send telemetry.

The phone icon shows the running count, `?` when observation is incomplete,
and “No window” for confirmed windowless devices. The menu lists device names,
iOS versions, process uptime and window status. An empty, complete observation
hides the icon. This does **not** mean an external drive is safe to disconnect.
Nothing is shut down automatically.

The first manual launch opens Settings, without requesting permissions.
Reopen the app to reach Settings and Quit even when the icon is hidden.
Reminders and login launch are separate, opt-in settings. Login launch does
not open Settings. If macOS blocks notifications, the menu continues to work.

## Install from CI

Requirements: macOS 14+, Apple Silicon, Git and an authenticated
[GitHub CLI](https://cli.github.com/) (`gh auth login`). No local Swift build,
Apple developer membership, `sudo` or Gatekeeper changes are needed.

From this checkout, after its **exact HEAD** has successful upstream push CI:

```sh
make install
open /Applications/SimWatch.app
```

The installer uses only `YarikMix/simwatch`'s `.github/workflows/test.yml`
push runs, never pull-request or fork artifacts. It checks the repository,
workflow, commit, GitHub artifact SHA-256 digest, bundle ID, arm64 executable
and localizations, then applies and verifies a local ad-hoc signature.
The artifact is named `SimWatch-macOS-arm64-<commit>`, containing
`SimWatch-macOS-arm64.zip`. Artifacts expire after 14 days; if CI is missing
or expired, installation stops rather than using another revision.
A failed download or validation leaves the previous installation untouched;
replacement failures restore it. Quit the running app before updating, then
reopen it. The installer never launches the app or changes login items or
notification permissions.

For an isolated install/update check, use an existing writable directory:

```sh
make install INSTALL_DIR="$(mktemp -d)"
```

### Установка

Нужны macOS 14+, Apple Silicon, Git и авторизованный GitHub CLI
(`gh auth login`). Выполните `make install` из этой копии репозитория после
успешного push-прогона CI для текущего коммита. Приложение попадёт в
`/Applications/SimWatch.app`; локальная сборка, `sudo`, платная учётная запись
Apple и отключение Gatekeeper не нужны. Для проверки без установки в систему
задайте `INSTALL_DIR` с существующим временным каталогом. Перед обновлением
завершите приложение и откройте его снова после установки.

При первом ручном запуске откроются настройки. Напоминания и автозапуск
включаются только по вашему выбору. При запуске вместе с системой настройки
не открываются. Когда значок скрыт, повторно откройте SimWatch: появятся
настройки с кнопкой завершения. Запрет уведомлений не мешает работе меню.

## Device controls

Choose **Show** or **Shut Down…** under a device in the menu. The device UUID
and PID distinguish identical names. Shutdown asks for confirmation, naming
the device and warning that tests may be interrupted; keeping it running is
the default. Actions recheck the UUID, PID and process start time after
locating tools and immediately before sending the request. A stale menu item,
ambiguous identity, incomplete process observation or unavailable target is
refused rather than applied to another session.

Only an explicit action locates `/Applications/Xcode.app` (including a
symlink to an external installation), verifies Apple signatures and uses its
own `simctl` and Simulator. It does not use global `xcode-select`, `PATH` or
device-set overrides. The exact UUID must already be booted as iOS in the
current user's **default device set**. Show uses `-CurrentDeviceUDID`; it
never issues a boot command. If the existing interface cannot be selected
unambiguously, Show refuses rather than opening a different device. Shutdown
uses only `simctl --set default shutdown <selected-UUID>`, never all devices,
signals to simulator processes, erase or force shutdown.

Each action has one 30-second deadline covering discovery, the command and
fresh passive confirmation. Shutdown succeeds only after a reliable snapshot
shows that the selected device is gone; Show waits for its window. Tool errors,
unknown results and timeouts are shown in a dialog. **Cancel Current Action**
stops waiting and terminates only SimWatch's own unfinished CLI helper, not
Simulator or a device. A request already accepted by the system may still
finish after cancellation or timeout; check the menu before retrying.
No permissions are reset or requested for these controls.

### Управление устройством

В меню устройства доступны **Показать** и **Выключить…**. UUID и PID помогают
различить одинаковые имена. Перед выключением нужно подтвердить выбранное
устройство; диалог предупреждает о прерывании тестов. По умолчанию устройство
остаётся включённым. Перед командой повторно проверяются UUID, PID и время
запуска. Старую кнопку нельзя применить к новой сессии.

Только явное действие ищет Xcode по `/Applications/Xcode.app`, в том числе
через символическую ссылку на внешний диск, и проверяет подписи Apple.
Глобальный выбор инструментов и переопределения набора устройств не
используются. Действия разрешены только для уже работающего симулятора iOS
в стандартном наборе текущего пользователя. Если нельзя однозначно выбрать
окно, «Показать» отказывает. Автоматического запуска устройств, массового
выключения, принудительного завершения и удаления данных нет.

Общий предел ожидания — 30 секунд, включая поиск инструментов, команду и
проверку результата свежим пассивным снимком. При ошибке, отмене или тайм-ауте
появится сообщение. Отмена прекращает ожидание, но не отменяет уже принятый
системой запрос. Перед повторной попыткой проверьте меню. Наблюдение остаётся
пассивным и не зависит от доступности Xcode.

## Core behavior

`SimWatchCore` accepts snapshots of running iOS simulators and returns device
identities that need a reminder after 300 continuous awake seconds without a
window. Each identity includes the device UUID, process ID and process start
time. Devices with the same name are tracked independently.

- A returning window or a reliably observed process exit ends an episode.
- Sleep, an unknown window state or an incomplete observation missing a device
  breaks a pending countdown, but never rearms an already delivered reminder.
- A due reminder is consumed only after the notification service accepts it.
  Disabled reminders, denied permission and delivery errors do not consume it.
- Known devices remain usable even when unrelated observation issues exist.
- State is held only in memory; a new monitor starts counting again.

Pass monotonic awake time in seconds to `Monitor.update`, and set `resumed` on
the first observation after waking. Its result stays due until the caller
passes successfully delivered identities to `Monitor.acknowledgeDelivery`.
An empty `Snapshot.issues` means the running-device list is complete; otherwise
missing devices cannot be assumed terminated. The caller supplies iOS-only
observations and schedules updates.
The monitor state machine performs no system observation, commands, disk
access or telemetry; the separate observation adapter supplies its snapshots.

GitHub Actions runs the focused MenuStateTests, MonitorTests, AlertsTests and
DeviceActionsTests and the complete `swift test` suite on `macos-15-intel` for pushes and pull
requests. Successful pushes to `main` and `feat/menu-monitor` also cross-build
the arm64 release
and package its application and localized SwiftPM resource bundle using
`ditto`, preserving executable permissions. No local build is required.
