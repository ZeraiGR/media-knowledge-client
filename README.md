# Media Knowledge client

Flutter client for a private media library. The app checks for stable releases and offers direct installer downloads.

## Upload and watch

Connect through Tailscale as the owner. On a new installation tap “Подключить
медиатеку” and paste the private HTTPS origin. Existing installations reuse
the saved origin. To change it, open “Настройки” → “Участники и доступ” →
“Подключение”. Update checks live under “О приложении и обновления”.

The chat client requires API v0.1.5 or later. Open an existing chat or choose
“Создать чат” in the active folder. Legacy recordings are available in “Настройки → Материалы без чата”.
Choose “Добавить” → “Добавить запись”, select one MP4, MP3, M4A or WAV file, enter a title
and optional description, tap “Сохранить” and keep the app open.
On Android the picker copies files in 64 KiB blocks to private storage excluded
from backup, so
leave enough free space for the file. Only its path and display name cross
the Flutter channel. Replacing or removing the file or closing the editor
clears the temporary copy. After a process interruption the next Android
file selection clears leftovers. Media bytes stream directly
to S3. API 0.1.6 uses multipart upload above 1 GiB.
A fresh URL is issued per part, with at most two retries of the current
part on transfer failures. The editor must stay open. The provider's
object size and available storage still apply. After confirmation, tap the recording in the chat. If confirmation fails,
retry while the form stays open. This does not repeat the upload.
If the selected file is unavailable, choose “Заменить файл” and select the
same file again. The progress bar shows bytes passed to the HTTP client.
Confirmation is a separate step.

On Android tap “На весь экран” in the upper right to expand the player.
Rotate the phone for landscape playback. Tap outside the controls to hide
or show them, even when paused. During playback they also hide after three
seconds of inactivity. Use Back to leave full screen. Picture-in-picture
requires device support and permission. The cast button opens Android's
screen casting settings.
Screen sharing can expose everything visible on the phone.

Open “Фрагменты” and tap “+”. Move each handle independently or drag the
selection or “Сдвинуть” to keep its length. Enter precise times as M:SS or
H:MM:SS with optional fractional seconds. “Просмотр” plays the selected
interval. Name it and save, or close and choose whether to discard the draft.
Tap a saved interval to play it. The “⋯” menu opens sharing, editing and
removal. Confirming removal clears only the interval and syncs that change.
On Android 8.1+ the client caches a cover and an eight-frame strip locally.
Older uploads and cache misses use a fresh signed URL to read byte ranges
directly from S3, up to 48 requests of 256 KiB per image. The time controls
remain available if the device cannot decode frames or the network fails.

Swipe a chat left to edit or remove it. Removing a chat moves its materials to
“Настройки → Материалы без чата”. Long press to pin it, reorder it or change its photo.
In “Настройки → Папки”, drag the left grip to reorder tabs. Swipe left or
use “⋯” to rename or remove a folder. To remove a populated folder, first
choose another folder. API 0.1.5 moves the chats together without changing
their IDs. A changed chat count cancels the transfer. The first tab
opens on restart. Chat names, folder assignments, posts and media metadata live on the server.
Theme and desktop pane dimensions remain device-local.
The library is owner-only. Choose “Добавить” → “Написать пост” for a text
post. The toolbar inserts Markdown with ++ for underline. Use the eye icon
to preview it. Enter a title and body, then save. The API stores full posts
in PostgreSQL (64 KiB JSON limit). Open a card for the full text or use
the pencil to edit. The private link is `mediaknowledge://post/{id}`.
The app does not fetch remote images embedded in posts.

The player resumes at the saved position and waits for Play. The client
can request a fresh URL for the same video on a
stream error. Video compatibility depends on device codecs. Keep the original.

## Repeat a saved clip (client 0.1.24)

Open “Фрагменты”, then “⋯” next to a clip and choose “Повторять по кругу”.
The player restarts at the first timestamp when it reaches the second.
Pause and full screen preserve the range. Tap the repeat indicator or
choose “Выключить повтор” to continue from the current position. Tapping
a clip normally still plays it once.

Changing clips, seeking manually, editing the range or leaving the recording
clears repeat mode. It is local to the current player session. Restarts use
the platform player's position events and seeks. Timing depends on the
decoder and available buffering. No new server or storage settings are needed.

## Search across chats (client 0.1.23)

On Android use “Поиск чатов и реплик” above the chat list. On macOS or
Windows use the magnifier above the chat list, Cmd+Shift+F or Ctrl+Shift+F.
The owner sees matching chat names and transcript cues from all their chat
folders. Results show the chat, recording and timestamp. Select a cue to
play it and close the player to return to the same query. The existing
in-chat search stays scoped to one chat.

Search runs on locally available cues. Posts, unfiled recordings and
recordings outside the current chat catalog are excluded. API 0.1.12
continues to sync transcripts. No new server deployment is needed.

## Private transcript sync (client 0.1.22)

Use API 0.1.12 or later and the same owner account on both devices. Open
the updated app first on the device with the original text. Existing local
cues, imports, speech recognition results and corrections sync automatically
through the private server. Readers cannot access the owner's transcript.
Only cue text and timestamps are sent. The index is built locally.

The app checks for changes while open (about every eight seconds) and on
resume. Offline edits stay queued across restarts. If two versions differ,
open “Транскрипция” → “Сравнить” and select the whole version to keep.
Closing the sheet defers the choice. If the encoded request exceeds 1 MiB,
the text stays local until shortened.

## Correcting a transcript (client 0.1.21)

Open “Транскрипция” and click the pencil beside a cue. Saving a correction
preserves the timestamp and refreshes the chat search on this device. Closing
the editor discards the draft. Replacing the complete transcript replaces
manual edits after confirmation.

If the public GitHub API reports a rate limit, the client resolves the
stable release on github.com. It only accepts a redirect to this repository's
stable version tag and checks the manifest version against that tag.

## Local speech recognition on macOS (client 0.1.20)

In the packaged app on macOS 13.3 or later, download a recording as the
owner and reopen it. Choose “Транскрипция” → “Распознать на Mac”. The
initial confirmation downloads the multilingual Whisper base model from
Hugging Face (141 MiB). The client checks its SHA-256 before use. The
model stays in Application Support. Recognition runs locally. The resulting cues sync as described above.

The bundled CPU worker reads the first audio track in 30-second blocks.
Russian speech and timestamps are approximate. Review the text and use
SRT/VTT import for corrections. Existing text is replaced only after
confirmation. Cancelling or closing the player discards unfinished work.

The DMG packaging step uses the checksum-pinned whisper.cpp b5907
XCFramework, builds the helper for arm64 and x86_64, and signs the staged
bundle ad hoc with the existing App Sandbox entitlements. Licenses are in
Contents/Resources. A plain Flutter build without the packaging step keeps
manual import available. The worker produces at most 1 MiB of cue data.

## Transcript search in a chat (client 0.1.19)

As the owner, open a recording, choose “Транскрипция” and import an SRT or
WebVTT file in UTF-8 (up to 1 MiB). Return to its chat and type a phrase into
“Найти в этой теме…”. Matching cues appear after matching materials. Select a
cue to play from its start, including when the saved position is different.
Opening a recording normally still uses the saved position.

Search ignores case, repeated spaces and the difference between е and ё.
A phrase may span two consecutive cues. Search runs locally on the owner's synced cues.

## Reader invitations (client 0.1.18, API 0.1.11)

Use “Настройки” → “Участники и доступ” → “Пригласить читателя” on an
enabled server. Choose a chat and the exact recipient login. Share the
single-use link privately. The invitation expires after 24 hours and grants
no network access. The recipient needs a separate Tailscale login with access
to the private server. Do not share the owner's credentials.

On a new installation open “По приглашению”, paste the link, verify the
server and accept the chat. On another device choose “У меня уже есть доступ”
and paste the HTTPS address or original invitation. This sends only a request
for existing grants and does not redeem the code again. Reader login is
separate from the owner library and requires a connection.

Readers can play confirmed media, read posts and keep private notes and
positions. Changes sync through the server. Unsent changes live in the
current chat session only. The client checks access every 15 seconds while
the chat is open. Revocation stops new playback links. Previously issued
links can remain valid for up to 15 minutes.

## Owner account (client 0.1.17, API 0.1.10)

Open “Настройки” → “Профиль”. The sheet shows the signed-in owner's
Tailscale login. A saved name takes precedence over the network display name.
If neither exists the field is empty. “Вы” labels your own posts and recordings
and is never uploaded as your name. Choose an avatar and tap “Сохранить”.
You can save a photo without entering a name. The editor stays open if the
local write fails. A pending photo retries on the next workspace refresh.

The first authenticated workspace response binds the previous profile, photo
version and pending changes to the original server and account ID. The binding
survives offline restarts. On another server the previous profile is not sent.
Reopen the library with Tailscale to sync changes. API 0.1.9 supports legacy
profile sync without an account ID or network display name. Deploy 0.1.10
first for account support. Version 0.1.17 only supports the owner.

## Offline copies (client 0.1.16)

Choose “Скачать на устройство” from a recording or post menu. “Настройки” →
“Скачанные” shows complete and partial copies, their combined size, pause,
resume and local removal. A downloaded post is a read-only snapshot. To
refresh it, remove that copy and download the post again. Removing a local
copy does not delete the original, bookmarks or viewing history. Local copies
remain on that device until removed, even after the original leaves a chat.

Files are stored in the application's support directory under downloads,
separated by server origin. A JSON file holds the material metadata. Media
streams directly from a validated S3 URL to a partial file. The signed URL
is never persisted. After a restart press resume to request a fresh URL.
The client verifies the byte range and length before making a file playable.
On a full response it restarts from zero. Keep the application open during
downloads. This version does not reserve free space or download in the background.

Local playback uses the same position and annotation keys as streaming.
Open the library with Tailscale after reconnecting to sync pending changes.
The full chat catalog, media uploads and cloud edits still require the API.

## Learning plan (client 0.1.15, API 0.1.9)

Open “Мой план” above chats on Android or in the desktop sidebar. Choose
“Настроить” to search by chat or material. Use “В план” on a post or recording,
or in a fragment's menu. In “Очередь” drag a grip to reorder items. Desktop
users can also focus a row and press Alt+Up or Alt+Down. Removing an item
from the queue keeps the original and its history.

The first item is current. Opening it does not mark it complete. Mark it
explicitly to advance. In “Пройденные” choose “На повторение” to queue
it again. A fragment opens just its range and has its own completion status.

The client imports local plannedVideos and completed.* once, then stores
a per-server snapshot and pending changes. The active library refreshes
GET /api/v1/plan on resume and every eight seconds. POST uses a revision.
After a conflict the client merges independent additions, respects removals
and keeps server order if both devices reordered. It keeps first completion
and most recent review. Clips wait for annotation sync. Retry pending changes
from the plan or leave the library open. Media still requires connectivity.

## Workspace sync (0.1.14, API 0.1.8)

Connect the device with the preferred workspace first. Explicit local preferences
seed missing fields. A new installation restores the profile name, chat pins and
order, empty folders and their order, and the visibility and order of recording
tabs. The app checks at startup, every eight seconds while active and on resume.
The most recent acknowledged snapshot stays in preferences. Pending differences
survive restarts. On conflict the app reads again, merges separate changes and
keeps the server version for simultaneous name or recording layout changes.
Older servers leave preferences local.

Profile and chat PNGs and generated JPEG covers travel directly to private S3.
Only confirmed versions are shared. Removing a profile picture syncs a deletion
marker. Android and macOS can supply cached or newly generated covers. Windows
can display a shared cover once one exists. Frame strips remain device-local.
Open the same chat on a second device to check restoration, then reorder folders
and remove the profile picture. Verify the first device updates while open.
Keep the study plan, theme and pane dimensions different on the two devices.

## Playback and annotation sync (0.1.13)

Use API 0.1.7 or later on the private network. The library imports saved
positions, notes, markers and fragments for known recordings. The old local
keys remain available for rollback. New edits are saved locally before sending.
Pending writes retry after a successful library refresh, including on resume.
The player checks the server before resuming playback. A conflicting position
keeps the server value, even after a rewind. Reopen the recording to continue
from that position. The player does not jump during playback.

Each annotation has its own ID. Independent edits merge and simultaneous
edits to the same entry keep both variants. Each recording has a 1 MiB JSON
limit for its full annotation set. A connection is still needed for media
streaming. Subtitles stay device-local.
Deploy the API first. Update the device with your preferred playback position first. Older devices have no shared revision, so the first imported position wins.

## Recording tools in 0.1.10

The pencil on a recording card edits its title and description through API 0.1.4.
The video, annotations and saved position keep their original IDs. Use
“Настройки → Профиль” to change the displayed name and profile image.

Starting with 0.1.11, Android selects profile and chat photos as JPEG, PNG or
WebP up to 20 MiB and 50 megapixels. The picker streams a temporary copy to
private cache and sends only the path to Flutter. The client keeps the image
descriptor alive through the first frame, creates a PNG up to 256 px on its
longest side, then removes the temporary copy. Tap “Сохранить” to keep it.
Cancelling or selecting an unreadable file keeps the previous selection.

Saved fragments split the scrubber and named marks appear as yellow ticks.
The list retains overlapping fragments even when only one can occupy that part
of the track. Use the sliders icon beside the tabs to reorder or hide sections.
Save the layout for all recordings. “Транскрипция” imports
UTF-8 SRT or WebVTT subtitles up to 1 MiB locally. Select a cue to seek.

Choose Share on a card, in the player or next to a fragment. A private
`mediaknowledge://video/{id}` link may include millisecond `start` and `end`
offsets. Android and macOS support opening and sending these links.
“Настройки → Открыть по ссылке” also accepts a pasted link.
The recipient must have owner access to the same library through Tailscale.
The app resolves the ID against its configured API and requests its own playback
URL. The link carries no server address, access token or signed URL.
Range playback limits the controls. It does not grant or restrict media access.

## macOS workspace

The desktop workspace in this checkout opens the first chat in the selected
folder. Right-click a chat to pin it, change its photo or edit it. Drag unpinned
rows to reorder them. Use the gear for settings and folder order. Open “Мой план” in the sidebar to manage your study queue.

Use ⌘N for a chat, ⌘O to attach a recording, ⌘F to search the current feed,
⌘R to refresh and ⌘, for settings. A recording opens on the right. Drag the
divider or focus it and use ←/→, Home or End. Double-click or press Enter on
the divider to restore its default width. Click the video to show or hide
controls. In the player use Space to pause or resume, ←/→ for ten seconds,
M to mute and F or a double-click for full screen. Escape returns to the
panel, then closes it.

AVFoundation reads the selected MP4 or a temporary S3 URL on a background
queue. It applies the track rotation and caches a JPEG cover and eight
thumbnails locally. A missing preview does not prevent playback or editing.
For a smoke test, open an existing recording, resize the panel during playback,
then open “Фрагменты” and check the strip and both drag handles.

## Development

Flutter 3.44.4 / Dart 3.12.2. Run `flutter pub get --enforce-lockfile`, `flutter analyze`, `flutter test`, then `flutter run` on a supported platform.

## Try S3 playback on macOS

Build the client with Xcode and Flutter using `flutter build macos --release`.
From this checkout, run the companion script from the adjacent
`media-knowledge` repository. Set `S3_SIGNER_SSH` to the configured probe
signer alias. Install FFmpeg with libx264 and drawtext or set `FFMPEG` to its path.

```sh
python3 ../media-knowledge/ops/storage/play_probe.py build/macos/Build/Products/Release/media_knowledge.app
```

The script generates a 190-second 720p MP4, uploads it directly to the private
bucket and opens the player. Pause at 01:30 and close the window. The script
reopens the same object with a new link. The player stays paused at the saved
position until you press Play. Compare the on-screen clock with the position
you paused at. Close the second window to remove that object version.
A separate run creates a new object and starts playing at zero.

On both launches the player requests focus on the current macOS desktop.
If you switch away, use ⌘Tab to return to the player before starting another run.

The launcher sets `MK_S3_PROBE=1` for the child process. The player requests
a URL over stdout and receives it on stdin. The regular Mac start screen also
accepts a fresh signed test URL via “Открыть видео из S3”. Only path-style
Yandex Object Storage links under `infra-probe/<UUID>.bin` are supported.
If opening fails, request a new link or enter a fresh one in manual mode.

During playback, a stream error or 12 seconds without progress triggers one
automatic link refresh in probe mode. A stalled seek retains its target.
The replacement player preserves play or pause and re-enables automatic
retry after five seconds of progress. If recovery fails, restore connectivity
and press “Получить новую ссылку”. In manual mode, paste a fresh link for
the same recording. A deliberate pause alone never triggers a retry.

`video_player` uses AVPlayer on Mac. Local preferences keep the playback
position in milliseconds by test object name, independent of the signature.
The player checkpoints about every two seconds and on pause or seek.
Finished recordings restart at zero. No owner media, account login or
cross-device synchronization is involved.

## Server connection

The address is saved locally after a successful readiness check. Each device needs Tailscale access. No personal hostname is embedded in the public build.

## Releases

Set `version: X.Y.Z+N` in pubspec.yaml, increment N, commit and push tag `vX.Y.Z`. GitHub Actions builds all four platforms. Android APK uses a persistent release keystore stored in GitHub secrets. The release contains APK, macOS DMG, Windows installer, SHA256SUMS and update-manifest.json.

The main screen displays the installed version and build number from package metadata, including when update checks fail. The running app checks stable releases at startup, resume and every four hours. Manual checks show a progress indicator, disable the check button while a request is running, and confirm the result in a snackbar, including when no update is available or the request fails. It offers the installer matching the OS and opens the direct HTTPS download in the system browser. Installation requires user confirmation. Checksums are published for manual verification; the app does not claim to verify an installer downloaded by the browser.

The macOS DMG includes installation instructions, an arrow and an Applications shortcut. Drag the app to Applications for a new install. If an earlier copy is in `~/Applications`, replace it in that folder instead to avoid two installed copies. The package layout is built by `packaging/macos/package.sh` with the macOS system tools.

macOS and Windows packages are unsigned. iOS is compiled without signing for CI only; it is not an installable IPA and is excluded from the update manifest. Apple Developer, signing and TestFlight remain to be connected. No app-store delivery is configured.

## Windows desktop (0.1.12)

This build enables the desktop layout and a Media Foundation playback plugin
on Windows. The 0.1.11+12 release installer does not include that plugin.
Use Ctrl+N to create a chat, Ctrl+R to refresh, Ctrl+O to add a recording,
Ctrl+F to search and Ctrl+, for settings. Windows uses system codecs. Paste
private links under Settings. Frame previews remain Android and macOS only.

## Project and operations

[Architecture and infrastructure](https://github.com/ZeraiGR/media-knowledge) · [Release and deployment guide](https://github.com/ZeraiGR/media-knowledge/blob/main/docs/infrastructure.md) · [GitHub Project](https://github.com/users/ZeraiGR/projects/1) · [Detailed documentation](https://github.com/ZeraiGR/personal-docs/tree/main/src/content/docs/personal/media-knowledge)

Secrets, private deployment addresses, owner media and local AI models stay outside Git.

## Chat management

Use the card's “⋯” to delete one recording or post. The chat header offers
“Очистить чат” for all posts and confirmed recordings, including those outside
the search filter. This requires the updated server. Clearing keeps the chat.
“Удалить чат” keeps its materials under “Настройки → Материалы без чата”.
This section appears only when it has content. The internal library chat is
excluded from chat lists, search and folder counts. Recording files stay in S3.

Clients check chat and material metadata every eight seconds while active
and once upon resume. A failed background check keeps the last good list.

## Collections (client 0.1.25, API 0.1.13)

Use the clip menu to add an excerpt to a named collection. Open «Мой план»
and select «Подборки». Drag the handles to change playback order. Tap a row
to open its original interval. Removing a reference keeps the source and
the learning queue intact. Unavailable clips remain visible but disabled.
The owner plan syncs collection IDs and ordered references alongside progress.
Concurrent removals win, independent additions are merged, and the server's
order wins when both devices rearrange the same clips.

## Collection management (client 0.1.26)

Use «⋯» on a collection to rename, duplicate or delete it. A duplicate
starts with the same ordered references and then changes independently.
Deleting a collection after confirmation syncs across the owner's devices
without removing annotations, media, other lists or queue entries.

## Practice (client 0.1.27)

Select «Начать занятие» to play the available excerpts in order. Each clip
uses a downloaded recording if available or requests a fresh playback URL.
The previous and next buttons jump to clip starts. Source failures offer
a retry. The session stops at the last boundary. Selecting a single row
still plays only that excerpt.

## Resume practice (client 0.1.28, API 0.1.14)

The active step is synced when a clip starts. «Продолжить» reopens that
clip at its beginning, even after reordering on another device. Completing
the last step or removing the active reference clears the bookmark. A copy
starts from the first clip. Recording playback position is independent.

## Repeat a session (client 0.1.29)

Use «Повторять занятие по кругу» in the session player. After the last clip,
playback restarts at the first available clip. The setting is local to this
session. Disabling it keeps the pause and current position. Clip transitions
can include a loading delay. Offline use requires local copies of each source.

### Подборка без сети · 0.1.30
В «Мой план» откройте «Подборки». Кнопка скачивания показывает оставшийся объём полных записей с учётом общих исходников и частичных копий. Скачивание можно приостановить. Android, macOS и Windows проверяют доступное место, если система сообщает его. После перезапуска приложение сверяет размеры файлов. При недоступном фрагменте подборка не получит отметку «Готово без сети».

### Фоновые скачивания · 0.1.31
Запускайте скачивание в открытом приложении. На Android сервис dataSync поддерживает передачу при сворачивании и блокировке. Сетевые ошибки вызывают до четырёх повторов с новой ссылкой и запросом оставшихся байтов. В разделе загрузок можно поставить передачу на паузу и повторить её. При завершении процесса система останавливает сервис. Откройте приложение и продолжите вручную. Системные ограничения времени и энергосбережения действуют. Это касается скачивания, загрузка новых файлов в хранилище по-прежнему требует открытого приложения.

### Плеер занятия · 0.1.32
Выберите скорость от 0,5× до 2× и при необходимости отразите видео по горизонтали. Эти параметры сохраняются между фрагментами до выхода из занятия. Касание видео скрывает и возвращает кнопки. На клавиатуре F переключает режим просмотра, Esc возвращает из полного экрана. На платформах без поддержки системного переключения видео занимает окно.

### Повторы фрагмента · 0.1.33
В плеере занятия откройте «Повторы фрагмента». Выберите 1, 2, 3, 5 или 10 проходов и паузу 0, 2, 5 или 10 секунд. Число включает первый проход. Пауза действует только между проходами одного отрывка. Отмена прекращает отсчёт и оставляет видео на паузе. Повтор всей подборки включается отдельно.

### Итоги занятия · 0.1.34
После последнего фрагмента нажмите «Освоено» или «Повторить» у нужных отрывков. Без выбора история и очередь остаются прежними. В «Мой план» на вкладке «Обучение» раскройте «Повторить сегодня». Здесь видны доступные фрагменты очереди, включая добавленные вручную. Они остаются до выполнения или удаления из очереди. Без сети изменения сохраняются на устройстве до синхронизации.

### Управление занятием на узком экране · 0.1.35
На телефоне кнопки «Повторы», скорость и зеркало находятся над перемоткой. Название занимает до двух строк. В полном экране кнопки находятся над видео. Настройте число проходов и паузу в одной нижней шторке, затем нажмите «Применить». Закрытие шторки сохраняет прежний выбор. После настройки плеер продолжает воспроизведение, если играло видео или аудио. В итогах кнопки «Готово» и «Начать сначала» остаются на месте во время прокрутки и при появлении статуса синхронизации.

### Синхронизация плана · 0.1.36
Если у плана остались неподтверждённые правки, нажмите «Изменения ждут отправки». В шторке видны названия, очередь, отметки и изменения подборок. При отсутствии сети приложение повторяет обмен после подключения. «Повторить отправку» запускает проверку вручную. Для правок, связанных с новой разметкой, сначала должна синхронизироваться сама запись. Сводка строится по отличиям от подтверждённого плана. Названия изменённых материалов для неё временно сохраняются на этом устройстве.

### Интервальные повторения (0.1.37, API 0.1.15)

Откройте «Мой план» → «Пройденные» → «Интервалы». Вспомните ответ или
повторите движение, сверьтесь с материалом и оцените попытку. В «Обучении»
появится список «По расписанию». Оценка назначает срок, просмотр сам по
себе его не меняет. Отключение сохраняет историю и ручную очередь.

Адаптация [SM-2](https://super-memory.com/english/ol/sm2.htm) начинает
с 1 и 6 суток после успешного воспроизведения по памяти. Дальше предыдущий
интервал умножается на коэффициент сложности и округляется вверх. Коэффициент
начинается с 2,5. «С трудом» уменьшает его на 0,14, «Легко» увеличивает
на 0,10. «Не вспомнил» возвращает материал через 10 минут и начинает серию
заново. Это ориентир для самопроверки. Сроки могут отличаться от оптимальных
для вас. Напоминания видны внутри приложения, автоматических скачиваний нет.

### Кнопки в шторке «Поделиться» (0.1.38)

Кнопки «Копировать» и «Поделиться» имеют одинаковый размер и радиус
углов 8 в обеих темах. Если для крупного текста мало места, они занимают
по строке. Общая тема задаёт прямоугольную форму и для вторичных действий.
Ссылки по-прежнему открываются только с доступом к закрытой медиатеке.

### Место для отдельной записи (0.1.39)

На карточке аудио или видео выберите «Скачать на устройство». В «Скачанных»
такую же проверку открывает продолжение или повтор после ошибки. До старта
видно, сколько займёт запись и сколько места останется. Для докачки клиент
вычитает размер пригодной части файла. Если места мало, передача не начнётся.
Скачанные копии можно удалить вручную, оригиналы останутся в медиатеке.

Если система не сообщает свободный объём, клиент предупреждает об этом
и позволяет продолжить. Приложение повторяет проверку после подтверждения,
но не резервирует место. Другие загрузки могут изменить остаток.
Проверка отдельной записи не касается текстовых постов.

### Удаление копии с устройства (0.1.40)

В «Скачанных» нажмите корзину рядом с записью. Перед удалением проверьте
размер копии и названия подборок. Пока вы не скачаете запись снова, для
воспроизведения её фрагментов понадобится сеть. Каждая подборка из плана
на этом устройстве указана один раз, даже если в ней несколько отрывков.

Для незавершённой загрузки виден размер скачанной части. После удаления
загрузку придётся начать заново. «Отмена» оставляет копию на устройстве.
«Удалить» сохраняет оригинал в медиатеке, разметку и место в занятии.

### История изменений и настройки записи (0.1.41)

Откройте «Настройки» → «История изменений». Верхняя строка показывает
установленную версию. Раскройте соседнюю версию, чтобы сравнить списки.
История доступна и на экране подключения. Данные входят в сборку. Перед
выпуском добавьте в начало `lib/releases.dart` запись с номером из
`pubspec.yaml`, коротким заголовком, изменениями и исправлениями.

В профиле адрес учётной записи находится под именем. Порядок вкладок
меняется за точечную ручку, а значок глаза управляет видимостью.
В «Поделиться» выберите момент или фрагмент. Значок глаза открывает
предпросмотр. Кнопки копирования и отправки передают ту же личную ссылку.
Получателю по-прежнему нужен доступ к медиатеке.
