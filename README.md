# MarkerPlayer

MarkerPlayer is a native macOS video player for reviewing cuts. Playback uses AVFoundation, the interface uses SwiftUI and AppKit, and notes are stored as local JSON beside the video. MarkerPlayer opens local files and blocks external media references. Playback, previews, and exports use system frameworks.

## Install from DMG

Download the latest `MarkerPlayer-*.dmg` from the GitHub Releases page, open it, and drag **MarkerPlayer.app** into **Applications**.

Because release builds are ad-hoc signed rather than notarized with an Apple Developer ID, macOS Gatekeeper will block the first launch:

1. Try opening **MarkerPlayer** once, then dismiss the warning.
2. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

Alternatively, clear the quarantine attribute in Terminal:

```sh
xattr -cr /Applications/MarkerPlayer.app
```

## Build and launch

Use macOS 14 or later with the Apple Command Line Tools and Swift 6.1 or later. An Intel Mac running macOS 15.7 is the intended setup. Run the build commands from this directory.

```sh
swift --version
swift build
./build.sh
open dist/MarkerPlayer.app
```

`build.sh` runs a release build with two compiler jobs, bundles the executable and app icon, declares common Finder video types, and verifies the ad hoc signature. The default build targets the current Mac. Run `./build.sh --universal` to build both Intel and Apple silicon slices with the installed macOS SDK and combine them with `lipo`.

To package a `.dmg` installer under `dist/`, run `./build-dmg.sh` (or `./build-dmg.sh --universal` to build a universal binary first).

For Finder opening, choose **Open With → MarkerPlayer** on an MP4 or MOV. If you want double-clicking to always use MarkerPlayer, pick it under **Get Info → Open with**, then click **Change All**. Opening a video directly or through Open Recent starts a new playlist. Opening a folder queues supported-looking files in that folder in Finder-style name order. The playlist has move-up and move-down controls.

## Review a cut

1. Open a video by dropping it onto the window, using the File menu, or opening it in Finder. MarkerPlayer remembers the last position for each video path.
2. Press **M** on a frame and type a note. **Return** saves it. **Esc** cancels it. Set the default pause behavior in **MarkerPlayer → Settings**. You can use **⇧M** to drop a marker immediately.
3. Press **I** on the first frame of a problem, then **O** on its last frame. The second key opens the note field for that range.
4. Click a marker on the seek bar or in the review sidebar to jump to it. Use the sidebar to search, filter, edit, delete, or check off markers.
5. Use **Markers → Copy Markers from Another Version** and choose the older video or its JSON file. MarkerPlayer copies notes using the original timestamps, retains markers past the end of the new cut, and uses matching IDs to avoid duplicate imports. If the edit shifted, adjust the copied marker times in the sidebar.

The built-in categories are Picture, Sound, Voice, Cut, Love it, and Other. Use **Markers → Edit Categories** to add, rename, recolor, or remove categories. Removing a category moves its markers to Other, or to the first category if Other was removed.

Use **Playback → Loop** to loop the full video or set points A and B on displayed frames. Use **Playback → Subtitles** to choose an embedded track, load an SRT file, or adjust delay by up to five seconds in quarter-second increments. A positive delay shows subtitles later. **Save Current Frame** captures the displayed video frame as a full-resolution PNG with the video's orientation applied.

## Keyboard shortcuts

The in-app list is under **Help → Keyboard Shortcuts**. Use Tab and Shift-Tab to move through controls with macOS Keyboard Navigation enabled. Text editors keep their normal typing and navigation keys.

| Shortcut | Action |
| --- | --- |
| ⌘O | Open video |
| ⇧⌘O | Open folder as a playlist |
| Space | Play or pause from the playback surface |
| ← / → | Jump back or forward 5 seconds |
| ⇧← / ⇧→ | Jump back or forward 30 seconds |
| , / . | Previous or next frame |
| ⌥← / ⌥→ | Previous or next video |
| ⌘J | Go to a time |
| V | Mute or unmute |
| ⌃⌘F | Enter or exit full screen |
| ⌘S | Save the current frame |
| M | Add a marker and open the note field |
| ⇧M | Drop a marker without a note |
| I / O | Set marker range start or end |
| Return / Esc | Save or cancel a marker draft |
| Esc | Clear a pending range start when the editor is closed |
| [ / ] | Previous or next marker |
| ⌘Z / ⇧⌘Z | Undo or redo a marker change |
| ⇧⌘C | Copy all notes as Markdown |

The macOS Now Playing controls support play, pause, scrubbing, and previous and next video while the system directs media commands to MarkerPlayer.

## Marker JSON

The adjacent file for `film.mp4` is `film.mp4.markers.json`. The first successful marker change creates it. The app writes a complete replacement beside the existing copy, synchronizes it, and publishes it atomically. If the video folder cannot be written, MarkerPlayer reports the fallback path under `~/Library/Application Support/MarkerPlayer/Sidecars/`. The app uses a hash of the video's full path to distinguish videos with identical names. You can reveal the active file in Finder from the File menu or sidebar.

MarkerPlayer checks the sidecar for changes about once a second, then reloads changed data and clears marker undo history for that video. Invalid JSON, unrecognized fields, unsupported versions, and unreadable files are preserved. Editing resumes when the app can read the sidecar again. If the file changed during a local save, MarkerPlayer reports the conflict and retains the other revision in a named recovery JSON file. If both the sidecar and the recovery location fail, the attempted edit stays available in the app for **Retry Save** or **Save Recovery Copy**.

Dates are ISO 8601 UTC. Frame numbers are zero-based. The start and end are seconds on the video timeline, and the start comes from the presentation timestamp associated with the rendered frame. At a constant 24 fps, 1.25 seconds is frame 30 and timecode `00:00:01:06`. At fractional frame rates the timecode is non-drop. With variable frame rates, the timestamp is authoritative and the frame number is an estimate based on nominal fps. `end` is omitted for point markers, and `frameNumber` is omitted if the nominal rate is unavailable. A marker's category must match a name in `categories`.

```json
{
  "formatVersion": 1,
  "videoFileName": "film.mp4",
  "duration": 63.5,
  "frameRate": 24,
  "categories": [
    { "name": "Sound", "color": "#B7A0F7" }
  ],
  "markers": [
    {
      "id": "8CC7B275-921B-4A25-9F06-A8E8AEF12B52",
      "start": 1.25,
      "end": 2.5,
      "frameNumber": 30,
      "timecode": "00:00:01:06",
      "category": "Sound",
      "note": "Remove the pop before the line.",
      "done": false,
      "created": "2025-01-01T00:00:00.125Z",
      "changed": "2025-01-01T00:00:00.125Z"
    }
  ]
}
```

Markdown exports include every marker in a table, including ranges and done status. **Copy All Notes** copies that table to the clipboard. CSV includes numeric times, frame metadata, and dates. YouTube chapters list starts to the nearest lower second, combine titles in the same second, and insert `0:00 Start` when needed. YouTube applies its own minimum chapter count and duration requirements.

## Verify

Run the executable checks from the project directory. They use Foundation and create scratch data under `.build`. They work independently of XCTest and Xcode.

```sh
swift run MarkerCoreChecks
```

The suite covers frame and timecode conversions, writing and reopening sidecars, fallback storage, damaged or unsupported sidecars, external edits, recovery after a save conflict, all three exports, and parsing overlapping SRT cues.

The following end-to-end check uses the macOS app.

1. Make a copy of `Fixtures/FrameCheck.mp4` inside the project. It is a six-second, H.264/AAC video at 1280×720 and 24 fps, with the frame index printed on every frame.
2. Open the copy in the app. Press Space to pause, then step a few frames with **,** and **.**. On a frame whose printed index you can see, press **M**, enter a note, and save it.
3. Check that the zero-based frame number in the sidecar matches the printed index. Quit with **⌘Q**, reopen the same file, pause, and select the saved marker. Check that the printed index matches.
4. Try an **I/O** range, toggle Done, undo and redo, save a PNG, and export the notes. With VoiceOver running, navigate the search field, a marker's jump button, and its Done checkbox.

During development the available workspace was Linux without Swift or macOS frameworks. The fixture was verified with FFmpeg. Swift compilation, the signed bundle, playback and exact-frame reopening, and macOS accessibility behavior require verification on the target Mac.

## Compared with VLC

MarkerPlayer uses AVFoundation's local codec and container support. It has no second playback engine, VLC filters, streaming, disc playback, casting, transcoding, or broad support for containers such as MKV, AVI, and WebM. The `PlaybackEngine` protocol isolates playback for a future engine. System Picture in Picture depends on macOS and uses the system's video layer. The review overlay and SRT subtitles stay in the main window, and subtitle delay is applied there. For sources without native frame stepping, MarkerPlayer falls back to seeking by nominal frame duration.

## License

MIT — see [LICENSE](LICENSE).
