# Umbra

A pure black photo gallery for the Mac, in the spirit of the old Picasa Photo Viewer: photos fly
out of the grid when you open them, the mouse wheel zooms at the pointer, and everything can be
done from the keyboard.

You point Umbra at **one folder**. That folder is your library. Photos and videos inside it show
up at once, and **albums are simply the folders inside it**, so what you see in Umbra is exactly
what is on disk and nothing is locked into a private database.

## Install

1. Open `Umbra.dmg`.
2. Drag **Umbra** onto **Applications**.
3. Open Umbra from Applications or Spotlight.

The app is signed locally, not with an Apple developer account. On the Mac that built it, it opens
normally. If you copy the DMG to another Mac and macOS refuses to open the app, go to
System Settings → Privacy & Security, scroll down, and click **Open Anyway**.

Built for macOS 15 or later as a universal app (Apple silicon and Intel). It has been tested on
Apple silicon with the current macOS; the Intel build and macOS 15 itself have not been tried.

## First run

Press **Return** (or click *Choose a Folder…*) and pick the folder that holds your photos, or let
Umbra create an empty `Umbra Library` in Pictures. You can also drop a folder on the window.

If the folder is in Desktop, Documents or Downloads, macOS asks once for permission to read it.

## What it does

**Browsing**
- Pure black interface with a justified grid (photos keep their shape) or a square grid
- Grouping by day, month or year, with a sticky date in the title bar as you scroll
- Sort by date, date added, name or size; filter by photos, videos, favorites or star rating
- Thumbnail size from tiny to huge: pinch, ⌘-scroll, or `+` and `−`
- Search by file name, album, year, month name, camera, or `favorite`
- Sidebar with Library, Favorites, Videos, Recently Added and the album tree
- Info panel with a colour histogram, camera and exposure details, and a map link when the photo has a location

**Viewing**
- Photos open by flying out of their thumbnail and fly back when closed
- Mouse wheel zooms at the pointer; trackpad pinches, pans, swipes between photos and pulls down to close
- Double-click or `Z` for 100%, full-resolution detail when zoomed in
- Filmstrip, soft glow of the photo's colours behind it, controls that fade away when idle
- Videos and animated GIFs play in place, with scrubbing and `J` `K` `L` control
- Slideshow with Ken Burns, crossfade or slide transitions, adjustable speed and shuffle

**Albums and organising**
- Create, rename, nest and delete albums; pick a cover photo
- Move photos with `M`, by drag and drop onto an album, or from the right-click menu
- Add photos from anywhere: drop files or folders on the window, paste, or press ⌘⇧I
- Favorites, 1–5 star ratings, rotation
- Delete goes to the macOS Trash, and ⌘Z brings it back
- Export, share, show in Finder, set as desktop picture
- Changes made in Finder show up in Umbra by themselves

**Photo editor and meme maker** (press `E` on a photo)
- Adjust: exposure, brightness, contrast, highlights, shadows, black point, saturation, vibrance, warmth, tint, sharpness, definition, noise reduction, vignette, grain, fade, and one-key auto enhance, with a live histogram
- Filters: 16 looks (vivid, dramatic, mono, noir, chrome, sepia, deep-fry and more) with a strength slider
- Crop: free or fixed shapes (square, 4:3, 3:2, 16:9, 5:4, 7:5, 2:1), straighten, rotate, flip
- Markup: pen, highlighter, line, arrow, rectangle, ellipse, text, plus blur and pixelate to hide things
- Meme: classic top and bottom text (Impact with outline), free text in 12 fonts, a caption band above or below the photo, stickers
- Undo and redo for every step, compare with the original, then **Save Copy** (a new file beside the original) or **Replace Original**

**Privacy**
- A password for your library: Umbra asks for it on opening and shows nothing until it gets it
- Lock at any time with ⌘L; lock by itself after 1, 5, 15 or 60 idle minutes, and when the Mac sleeps or the screen locks
- Optional Touch ID to unlock
- **Locked Album**: photos and videos you move there are encrypted with your password and leave the library folder
- Optional: hide Umbra while another app is in front, keep it out of screenshots and screen sharing, and remove the location from photos you export, share, copy or drag out

**Keyboard**
- Press `?` for the full list, or ⌘K for the command palette, which can run every command and jump to any album

## Keyboard shortcuts

| Browsing | |
|---|---|
| Move between photos | Arrow keys |
| Extend the selection | ⇧ + arrow keys |
| Page, first, last | Page Up/Down, Home, End |
| Open | Return or Space |
| Select all / deselect | ⌘A / Esc |
| Bigger / smaller thumbnails | `+` / `−` |
| Change grouping / grid layout | `G` / `L` |
| Search | `/` or ⌘F |
| Jump between sidebar and photos | Tab |
| Library, Favorites, Videos, Recent, Albums | ⌘1 … ⌘5 |
| Back / forward | ⌘[ / ⌘] |
| Sidebar / info panel | ⌘\ / `I` |
| Command palette / shortcut list / settings | ⌘K / `?` / ⌘, |

| Viewer | |
|---|---|
| Previous / next | ← / → |
| Zoom in / out / 100% or fit | `+` / `−` / `Z` |
| Close | Esc, Return or Space |
| Filmstrip / hide controls | `T` / `H` |
| Slideshow | `S` |
| Video: play, back 5 s, forward 5 s, mute | `K` (or Space), `J`, `L`, ⇧M |
| Full screen | ⌃⌘F |

| Organising | |
|---|---|
| Favorite | `F` |
| Rate / clear rating | `1`–`5` / `0` |
| Rotate | `R` / ⇧R |
| Move to album | `M` |
| New album / rename album | ⌘N / F2 |
| Add photos and videos | ⌘⇧I |
| Move to Trash (asks first / at once) | ⌫ / ⌘⌫ |
| Undo | ⌘Z |
| Copy / paste / export | ⌘C / ⌘V / ⌘E |
| Show in Finder / share | ⌘⇧R / ⌘⇧S |
| Open another library | ⌘⇧O |

| Photo editor | |
|---|---|
| Open the editor on a photo | `E` |
| Adjust, Filters, Crop, Markup, Meme | `1` `2` `3` `4` `5` |
| Save as a new photo / replace the original | ⌘S / ⇧⌘S |
| Undo / redo | ⌘Z / ⇧⌘Z |
| Compare with the original | `\` (or press and hold the photo) |
| Reset everything | ⌘⌫ |
| Deselect, then close | Esc |
| Adjust: choose a control / change it / reset it / auto | ↑ ↓ / ← → (⇧ bigger, ⌥ finer) / `0` / `A` |
| Filters: choose / strength | arrow keys / `−` `+` |
| Crop: move / resize / straighten / rotate / flip / shape | arrows / ⇧ arrows / `[` `]` / `R` / `H` `V` / `A` |
| Markup tools | `V` select, `P` pen, `H` highlighter, `L` line, `A` arrow, `R` rectangle, `O` ellipse, `T` text, `B` blur, `X` pixelate |
| Markup and meme items: next / move / size / tilt / colour / delete | Tab / arrows / `−` `+` / `,` `.` / `C` / ⌫ |
| Meme: top text, bottom text, new text, caption band, sticker | `T` `B` `N` `K` `S` |
| Meme text: caps, outline, box, font | `U` `O` `G` `F` |
| Line break inside text | ⌥↩ |

The keys for the tab you are on are always listed under the photo.

| Privacy | |
|---|---|
| Lock Umbra | ⌘L |
| Unlock | type the password, Return |
| Open the Locked Album | ⌘6 |
| Move the selected photos to the Locked Album | ⇧⌘L |
| In the Locked Album: open / move back to the library / export a copy / delete for good | Return / `U` / ⌘E / ⌫ |
| Password, auto-lock and the other privacy switches | ⌘, (Settings, at the top) |

## How your files are treated

- **Your files change only when you ask.** Rotation, favorites, ratings and album covers are saved
  in a small hidden folder, `.umbra`, inside your library. Delete that folder and you lose only
  those marks, never a photo. Two commands do change files, and both say so before they act:
  *Replace Original* in the editor and *Move to Locked Album*.
- **Edits.** *Save Copy* writes a new file next to the original, named like `IMG_1234 edited.jpg`,
  and leaves the original alone. *Replace Original* puts the edited photo in the original's place
  and moves the original to the Trash; ⌘Z brings it back. The camera details, date and location
  are carried over to the edited file.
- **An album is a folder.** Moving a photo to an album moves the file into that folder. A photo
  lives in one album at a time.
- **Adding photos copies them** into the library; the files you added from stay where they were.
  If a name is already taken, the copy gets a number added.
- **Deleting moves files to the Trash.** Deleting an album asks whether to keep its photos (they
  move up one level) or send everything to the Trash.
- Thumbnails are cached in `~/Library/Caches/com.funworkspace.umbra` and can be cleared in Settings.

Formats: JPEG, PNG, HEIC, TIFF, WebP, AVIF, GIF, BMP, common camera RAW files (DNG, CR2, CR3, NEF,
ARW, RAF, ORF, RW2 and others macOS can read), and MOV, MP4, M4V video.

## Privacy, and what it does and does not protect

Set a password in Settings (⌘,), under Privacy.

- **The password locks Umbra, not the folder.** While Umbra is locked it shows nothing from the
  library and accepts no commands. The photos in the library are still ordinary files, so anyone
  who can open the folder in Finder can open them. Use the Locked Album for things that must stay
  private.
- **The password belongs to the library folder.** It is kept in a hidden folder, `.umbra-locked`,
  inside the library, so it still applies if you move the library or reinstall Umbra. The password
  itself is never stored: it is stretched (PBKDF2, 600,000 rounds) into a key that unwraps a
  random master key.
- **The Locked Album is encrypted** (AES-256-GCM). Moving a photo or video there encrypts it, checks
  that the encrypted copy decrypts back to exactly the same file, and only then removes the original
  from the library folder. It does not go to the Trash. Names, dates and thumbnails are encrypted
  too, and Umbra's cached thumbnails of it are deleted. Viewing decrypts in memory; nothing
  unencrypted is written to disk, videos included. *Move Back* returns a file to the album it came
  from, unchanged, with its dates, favorite, rating and rotation.
- **There is no password reset.** If you forget the password, the Locked Album cannot be opened by
  anyone. The rest of the library is unaffected: delete the `.umbra-locked` folder in Finder
  (press ⌘⇧. to see hidden files) and Umbra opens the library without a password, but everything in
  the Locked Album is gone with it. Back that folder up along with your photos.
- **Touch ID opens Umbra, not the Locked Album.** The album asks for the password once after each
  unlock by fingerprint.
- **Older copies are outside Umbra's reach.** A photo that was in a Time Machine backup, a cloud
  sync or the Trash before you locked it away is still there.
- **Wrong passwords slow down.** After three misses each further try has to wait, up to a minute.
- **Remove location** takes the GPS data out of photos as they leave Umbra (export, share, copy,
  drag) without recompressing them. The files in your library keep it. Videos and RAW files go out
  unchanged.
- **Keep Umbra out of screenshots** asks macOS to leave the window out of screenshots, recordings
  and screen sharing. It cannot stop someone photographing the screen.

## Not included

- Faces, maps view, iCloud or Apple Photos library import.
- Editing videos, layers, healing or curves. An edited RAW photo is saved as a JPEG, and an edited
  GIF as a still PNG of its first frame.
- Editing or slideshows inside the Locked Album: move a photo back to do more with it.
- A Live Photo appears as a separate photo and short video, as it is on disk.

## Building it yourself

No Xcode needed, only the Command Line Tools (`xcode-select --install`):

```sh
./build.sh
```

This produces `build/Umbra.app` and `build/Umbra.dmg`.

The code is Swift (SwiftUI on AppKit) in `Sources/Umbra`: `Core` reads the folder, makes
thumbnails, renders edits (`EditEngine`) and does the encryption (`Vault`); `App` holds the state,
commands and keyboard handling; `UI` holds the views.
