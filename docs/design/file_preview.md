# Universal file preview from the overview — design notes

Status: **implemented, playback included.** The preview slot renders text,
raster images, SVG, binary hex and a metadata fallback; PDF pages, documents
as Markdown, a video's poster, an audio file's tags and cover, archive
listings and font samples, and plays video and audio. Nothing but Veshell is
needed: see [Backends as built](#backends-as-built).
Companion to
[`file_explorer_ephemeral_launch.md`](file_explorer_ephemeral_launch.md); the
explorer contract lives in
[`specifications/file_explorer.md`](../specifications/file_explorer.md).

## Goal

Preview **any** file inline in the overview, without launching an external
application: text, images, video, audio, PDF, office documents, archives,
fonts, binary blobs and directories.

## Where the preview lives (decided)

The preview takes over the **`OverviewContent` region** — the exact slot that
holds the Helm dashboard and the selected ephemeral window
(`lib/overview/widget/overview_content.dart`). The Files list stays in the left
`SearchEngine` column, so the overview becomes list-on-the-left,
preview-on-the-right without any new layout.

The displayed content is the overview's selected `OverviewContent`. The panel is
the Helm followed by `Overview.contentList`, which holds ephemeral windows and
file previews as peers, so several previews can be open at once:

1. a **preview tab** → the preview of its file;
2. an **ephemeral window tab** → its surface;
3. the **Helm** dashboard.

Selecting a file in Files mode opens or reuses a preview tab and displays it:
while a preview is selected the tab's `FileEntry` is replaced in place;
otherwise an existing tab for the path is selected, or a new preview tab is
appended. Previews persist until closed: clearing the row selection, changing
the filter or mode, or switching to another tab leaves them open. The row
selection (`int? selectedIndex`) is separate and only drives the list highlight;
other producers (search results, notifications) can open tabs later.

Interaction (decided): a single click **selects and previews** any entry — a
file previews, a directory highlights (with a folder summary in the slot); a
double click **opens** — a file through its handler (the
[ephemeral-launch](file_explorer_ephemeral_launch.md) path), a directory by
entering it. `ArrowUp`/`ArrowDown` move the selection and `Enter` opens, so the
keyboard matches the double click.

## What "universal" means — the fallback chain

Nothing should be a dead end. Resolution order per file:

raster image → SVG → PDF / office (rasterised) → video poster → audio metadata →
text → archive listing → font sample → binary hex → **metadata + "Open with…"**.

The last step is the terminal fallback for every file type.

## Architecture

A shared module `lib/file_preview/` (reusable beyond the explorer), following
the usual `model/ provider/ widget/` split.

- `PreviewKind` — `text`, `image`, `svg`, `pdf`, `office`, `video`, `audio`,
  `archive`, `font`, `binary`, `directory`, `unsupported`.
- `FilePreview` — a Freezed union carrying each kind's payload
  (`TextPreview`, `ImagePreview`, `VideoPreview`, `AudioPreview`, …).
- `previewKindProvider(path)` — classify by MIME (`xdg-mime query filetype`,
  extension fallback).
- `filePreviewProvider(path)` — `AsyncValue<FilePreview>`, `autoDispose`,
  cancelled when the selection changes.
- Per-kind loaders; heavy ones shell out and cache.
- `FilePreviewView` — one widget that switches on the union.

## Per-type backends

`xdg-mime`/`xdg-open` are already relied on in `file_opener.dart`, so the same
"system tool as an aid" stance applies here.

| Category | Detect (MIME) | Backend | Rendered as |
|---|---|---|---|
| Text / code / config / csv / md | `text/*`, extension | `dart:io` read, cap ~2 MB, NUL sniff, `utf8.decode(allowMalformed)`, in an isolate | `SelectableText`, monospace, scroll |
| Raster image | `image/png,jpeg,gif,webp,bmp` | Flutter's built-in codecs | `Image.file` with `cacheWidth/Height`; animated GIF/WebP free |
| SVG | `image/svg+xml` | `flutter_svg` (already a dependency) | `SvgPicture.file` |
| PDF | `application/pdf` | poppler `pdftoppm`/`pdftocairo` (present) → PNG pages in cache | page images / page view |
| Office | ooxml/odf | `soffice --headless --convert-to pdf` (present), lazy | PDF path |
| Video | `video/*` | `ffprobe` metadata + `ffmpeg` poster frame (present) | poster image + metadata |
| Audio | `audio/*` | `ffprobe` metadata + `ffmpeg` embedded cover | cover image + metadata |
| Archive | zip/tar/gz/… | `unzip -l` / `tar -tf` / `7z l` | entry list |
| Font | font/* | Flutter `FontLoader` sample | sample text |
| Binary / unknown | anything else | read first bytes | metadata + hex dump |
| Directory | `inode/directory` | explorer listing | the list |

## Backends as built

What was built; the table above is the original plan. No external program is
run: a preview relies only on Veshell and the GStreamer it already requires.

- **Classification** is by extension only, in
  `lib/file_preview/provider/file_preview.dart`, so selecting a file never
  spawns a process to learn its type: an unknown extension is sniffed as text
  or binary.
- **`veshell preview <kind> <file> <directory>`** (`src/embedder/preview/`) is
  a subcommand of the compositor's own binary, answered before anything else
  starts. It writes `preview.json` and the images it names into the
  directory. It runs in a process of its own, so a file that crashes or hangs
  a decoder takes only it down. The shell kills it past its time (15 to 30 s
  depending on the kind) or when the preview is dropped (`autoDispose`: the
  selection moved on).
  - `pdf`: [hayro](https://crates.io/crates/hayro) renders the first 8 pages,
    1200 px on their long side. It prints a line per page as soon as the
    page is written (`{"page":"page-01.png","pageCount":13}`), and the
    preview, a stream, shows the pages read so far from the staging
    directory: the first page shows while the next are rendered. The last
    step is the published entry; its pages replace the staged ones without a
    blank (`gaplessPlayback`).
  - `document` (doc/docx, xls/xlsx, ppt/pptx, odt, ods, odp, rtf, epub):
    [anydoc](https://crates.io/crates/anydoc) converts it to Markdown, in a
    few milliseconds. The shell renders it with its own widgets
    (`markdown_view.dart`, on the `markdown` parser), so it reads at any
    width; images show their description. Markdown files are rendered the
    same way, without the helper. A document without text falls back to its
    details.
  - `audio`: [lofty](https://crates.io/crates/lofty) reads the tags, the
    length and the embedded cover; a format it does not read goes through
    GStreamer.
  - `video`: a GStreamer `playbin` reads the streams and tags, and grabs one
    frame a tenth in as the poster. The streams decide video or audio, so an
    audio-only `webm` previews as audio.
  - `archive` (zip, jar, apk, 7z, tar plain or gz/bz2/xz/zst): the entries,
    up to 1000. A zip's are read from its central directory, without
    decompressing anything.
  - `image` (tiff, tga): converted to PNG, at most 1200 px.
  - `thumbnail-<kind>` (pdf, video, audio, image): one picture at most
    256 px for a folder's strip, `thumbnail.png` (a song's embedded cover as
    it is), or `nothing`. The shell runs two at once, caches them apart from
    the previews, and decodes raster images and SVGs itself.
- **Images and SVGs** zoom and pan (`zoomable_view.dart`): the wheel or a
  pinch zooms where the pointer is, up to 16×, never out past the whole
  picture; a drag pans; a double click zooms in 3× there, or back out. An SVG
  is drawn as vectors, sharp at any zoom. A new file shows whole.
- **Fonts** (`ttf otf`) are loaded with `FontLoader` under a family of their
  own, once per file version, and set in a few sizes with a pangram of the
  shell's language.
- **Cache:** what the helper makes is cached under
  `$XDG_CACHE_HOME/veshell/preview/<fnv64(kind, path, mtime, size)>/`, one
  directory per file version. It is made in a staging directory and
  published by a rename, so a cancelled or failed run leaves nothing behind
  and two previews of the same file can race safely. Past 200 entries the
  oldest are dropped.

## Playback (built)

`src/embedder/media_player.rs` plays a file in the compositor with a
GStreamer `playbin`:
- **Sound** goes to the session's audio server.
- **Video:** frames are converted to RGBA no larger than 1920 px. The event
  loop uploads the newest one into an external texture, the way a client's
  shared-memory buffer is imported. The shell paints that texture with
  `Texture`.
- **Driving it:** the shell uses `media_player_open`, `_command` (play, pause,
  seek, volume), `_state` (polled every 250 ms while shown) and `_close`.
- **Lifetime:** the file is opened on the first play, not on selection, and
  closed when the preview goes. Playing again at the end starts over.
- **Keys:** the Files app keeps the keyboard on its list, so Space reaches it,
  not the preview: it hands Space to the media preview it shows
  (`MediaPlaybackScope`), which plays or pauses. Without one, Space is left
  alone.

The notes below were written before it was built.

## Video / audio playback — the hard part

Flutter has no built-in video playback on Linux and the official `video_player`
has no Linux desktop implementation. Two viable paths:

**A. Rust + GStreamer → external texture (architecture-aligned).** The
compositor already registers external textures
(`FlutterEngine::register_external_texture`,
`mark_external_texture_frame_available` in
`src/embedder/flutter_engine/mod.rs`) and creates texture ids in
`src/embedder/state.rs`; Dart renders them with `Texture(textureId:)`
(`lib/wayland/widget/surface.dart`). The Flutter Linux embedder also exposes
`FlPixelBufferTexture` (CPU RGBA) in
`src/shell/linux/flutter/ephemeral/flutter_linux/`. GStreamer is already a Rust
dependency (`gstreamer 0.24.5`, used for encoding in
`src/embedder/capture/recording.rs`). This gives full control — decode, audio
sink, seek, sync — but is a real project.

**B. A Flutter plugin (`media_kit` / libmpv).** Fastest to try, but adds a
native dependency and a plugin that must register textures in this custom
embedder; needs a spike to validate.

Recommendation: ship the **poster frame + metadata** first and treat in-shell
playback as its own milestone (spike B, fall back to A). *Built as A, with
the CPU upload of [Playback (built)](#playback-built) rather than a GL
texture straight from GStreamer.*

## Making it instant (performance)

Selection must feel instantaneous. The preview slot already exists, so there is
no layout work — only content. Rules:

- **Select on the first tap.** The lists avoid Flutter's `onTap` +
  `onDoubleTap` pair, which delays `onTap` by the whole 300 ms double-tap
  window; they select on tap and detect the double click themselves, so the
  highlight never lags behind the click.
- **Classify by extension first**, never spawn a process on the hot path.
  `xdg-mime` is a fallback only for unknown extensions (a spawn is 10–30 ms).
- **Two-phase render**: keep the previous preview visible (or show a lightweight
  skeleton) and swap content in when ready, so selection never blocks.
- **Cache decoded images**: a stable `FileImage` keyed by `path + mtime`, decoded
  at display size (`cacheWidth`/`cacheHeight`), plus `precacheImage` for the
  selected file and its neighbours.
- **Warm on listing**: prefetch bounded, idle-time metadata/thumbnails for
  visible rows (debounced) so the first selection is already hot.
- **Text**: read a capped prefix (~256 KB) for the instant view and continue in
  the background; decode off the UI isolate.
- **Derived artifacts** (posters, PDF pages, converted office PDFs) cached on
  disk under `$XDG_CACHE_HOME/veshell/preview/<hash(path, mtime, size, recipe)>`,
  generated asynchronously with a spinner and reused instantly afterwards.
- **Cancel and debounce** on rapid selection changes (`Super+W`/`Super+S`):
  compare a path token, drop stale results, kill in-flight external tools.
- **LRU eviction** and cleanup at shell start.

## Security and robustness

- Treat every file as data; never execute it.
- Bound source reads and external-tool runtime; quote/escape paths.
- Malformed or unsupported input → an error state with "Open with…", never a
  crash or a hung shell.

## Phasing

1. **Framework + pure-Flutter types** — module, `FilePreview` union, resolver,
   renderer; text, raster image, SVG, binary hex, metadata fallback.
2. **Rasterising backends** — PDF via poppler, video poster / audio metadata
   via ffmpeg, artifact caching.
3. **Playback + documents** — in-shell video/audio (spike), office via
   LibreOffice, archive listing, font sample.

## Keyboard and focus (mechanics)

The overview's [keyboard contract](../specifications/overview.md#keyboard) is
`Super+W`/`Super+S` to move the selection, `Super+D` to open, `Super+A` to go up
to the parent directory, and `Super+Tab`/`Super+Shift+Tab` to switch search
modes. Implementation notes:

- The shortcuts are declared **locally in the overview subtree** with a
  `Shortcuts` widget — `OverviewShortcuts`
  (`lib/overview/widget/overview_shortcuts.dart`), which sits above both the
  search engine and the content pane so the `Super` chords and `Escape` act
  whatever holds focus — so they win over the global `VeshellShortcutManager`
  (`lib/shortcut_manager/widget/shortcut_manager.dart`) and are not forwarded to
  clients. While the overview is open they intentionally shadow the global
  `super+w/s/a/d` workspace/tileable hotkeys
  (`extra/settings/default/settings.json`).
- Client surfaces deliberately do **not** consume `Tab`/`Space`/`Enter`/arrows:
  `SurfaceFocus` maps them to an action with `consumesKey => false`
  (`lib/wayland/widget/surface/surface_focus.dart`) so the Wayland client
  receives them. The overview's own `Super` chords must consume the key
  (default `consumesKey => true`) while the overview has focus.
- `Super+<key>` chords must not toggle the overview. `_ShortcutManager` toggles
  when `Super` is pressed and released alone, clearing its flag only when it
  *sees* another key go down — but a locally consumed chord stops propagation,
  so the manager may never see the other key and would still toggle on release.
  Its sole-`Super` detection must be made robust (listen through
  `HardwareKeyboard`, or handle the chords in the manager) rather than rely on
  `handleKeypress` seeing every key.
- Because navigation is `Super`-modified, the search input keeps focus for
  typing and there is no `Space`-versus-space conflict.

## Open questions

- Syntax highlighting / line numbers for text — worth a dependency?
- Is a full LibreOffice conversion acceptable for office previews? No:
  documents are converted to Markdown by anydoc in Veshell itself, which
  shows their content, not their page layout.
- Prefetch aggressiveness: how much to warm without wasting I/O?
- Does the preview slot also get used when a file is selected outside the Files
  pane (search results, notifications)?
