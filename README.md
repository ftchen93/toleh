<p align="center"><img src="docs/icon.png" width="160" alt="The icon: a round head glancing aside, with two lenses for eyes and a play button in each"></p>

# Toleh

**A Mac app that edits your 360° videos for you.** Drop in what your Insta360 recorded. Toleh watches it, picks the good moments, flies the camera through them, cuts on the beat of a song, and gives you a normal video, wide or tall.

Everything happens on your Mac. The app isn't allowed to use the internet at all.

*Toleh* is Malay for turning your head to look.

https://github.com/user-attachments/assets/fe9c5253-34d8-4b29-8731-b5c0f821409f

*The intro: 38 seconds, better with the sound on. The draft in the middle is a real one, made by Toleh out of four still panoramas. Also in [full quality](https://github.com/ftchen93/toleh/releases/download/v1.3/Toleh-film.mp4) (57 MB).*

![Toleh with a draft that starts as a tiny planet](docs/toleh.jpg)

## What it does by itself

![Six moments of a draft: the tiny planet, the way down, a lake at sunset, a swing to the other side, a cloister, and the end](docs/draft.jpg)

*Six moments of a 16 second draft, just as Toleh made it, out of two panoramas.*

- **Watches your footage.** It finds people, animals, smiles, laughter, voices and scenery, and stays away from shaky and dark parts.
- **Makes a draft** of 15 seconds, 30 seconds, a minute, or everything that's good. Shots come in the order they were filmed, and every video gets one if it fits.
- **Flies the camera.** The draft starts as a tiny planet and comes down to the people in it. In between, the camera swings, rushes in and glides past, and rests after every big move.
- **Sees more than you.** It works out who holds the camera, so the video isn't all selfies. Birds, fish, cats and dogs get a shot of their own.
- **Puts a song under it** and moves every cut onto the beat. 56 songs come with the app, all in the public domain. The song makes room when somebody laughs or talks.
- **Fixes the light** shot by shot: faces in the dark, blue light in an aquarium.

## What you can change

- Who or what it's about, how long it is, wide or close, calm or lively. Or press *Surprise Me*.
- Another angle of the same moment, another moment, another order, another song, or a song of your own.
- Turn the view with the mouse, and it stays where you put it.
- Keyframes, following somebody, trimming, splitting, speed (0.25× to 16×), light and colour, volume.
- 16:9, 9:16, 3:4 or 1:1, up to 4K, in H.265 or H.264. With H.265, 10-bit footage stays 10-bit.

Your footage and your songs stay where they are and are never changed. Everything can be undone.

## Get it

1. Download **Toleh-1.3.dmg** from the [latest release](https://github.com/ftchen93/toleh/releases/latest), open it, and drag Toleh into Applications.
2. Open Toleh. Your Mac will block it the first time, because the app hasn't been checked by Apple. That needs a paid developer account, which this project doesn't have.
3. Go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once.

If you'd rather not trust a download, [build it yourself](#build-it) from the code here.

## What you need

- A Mac with **macOS 15** or later.
- **Footage**: `.insv` files straight from an Insta360 X-series camera, or any 360 video that's twice as wide as it's high (MP4 or MOV).
- Only if you build it yourself: **Xcode 26** or later, free from the App Store. You don't need a paid developer account.

| | |
|---|---|
| Tried | Insta360 X5 and X6 files; a Mac with an M2 Pro, macOS 26 and Xcode 26.6 |
| Should work, never tried | Insta360 X3 and X4 files (same format); Macs with an Intel processor; the download on any Mac but the one it was made on; other versions of Xcode 26 |
| Not there | Subtitles, saving the stitched 360 video, an iPhone version |

## Build it

Download or clone this project, then run this in its folder:

```
scripts/build_mac.sh
```

A minute or two later the app is at `dist/Toleh.app`. Drag it into Applications. Or open `Toleh.xcodeproj` in Xcode and press Run.

An app you build yourself opens like any other, without the warning.

## Use it

1. **Drop your videos into the window**, or the whole folder from the camera, and a song if you like.
2. **Wait a few seconds** for the draft. 24 seconds of 8K footage take about 4 seconds on an M2 Pro, ten minutes about two minutes. Each video is watched only once.
3. **Change what you don't like** in the *Draft* panel. For everything else there's *By Hand*.
4. **Export** with ⌘E.

| Key | |
|---|---|
| Space | Play, pause |
| ← → | One frame (15 with ⇧) |
| ↑ ↓ | Previous, next keyframe |
| K | Add or remove a keyframe |
| F | Follow somebody |
| `[` `]` | Trim the start or end of the clip to the playhead |
| ⌘B ⌘D ⌫ | Split, duplicate, delete |
| ⌥⌘← ⌥⌘→ | Move the shot earlier, later |
| ⌘N ⌘I ⌘0 | New project, add video, all projects |
| ⇧⌘M ⇧⌘D | Choose a song, make a new draft |
| ⌘E ⇧⌘P | Export video, save photo |
| ⌘Z ⇧⌘Z | Undo, redo |

Good to know:

- **Film in 8K if you can.** A normal video shows only a part of what a 360 camera sees, so 4K footage gets soft.
- Where the two lenses meet, at the sides of the camera, things that are very near look blurred. Point a lens at people.
- HDR footage (Dolby Vision, HLG) becomes normal colour. I-Log stays grey.
- Songs from Apple Music and other subscriptions are protected and can't be used.
- The 56 songs were picked by measuring hundreds of them: a steady beat, and nobody singing. Nobody has listened to them all.
- If a website says that one of these songs belongs to somebody, you can object: [About.txt](TolehKit/Sources/TolehMedia/Resources/Songs/About.txt) says where each one is from.

## Privacy

Toleh runs in Apple's sandbox. It can read only the files you give it, and it has no permission to use the network.

So that it has to watch each video only once, it keeps notes about it: where people and animals were, and numbers that describe what people look like, to recognise them in the next video. The notes stay on your Mac, in `~/Library/Containers/dev.toleh.app/Data/Library/Caches/Watched`. You can delete them at any time.

## How it works

Swift and SwiftUI, with Metal for the pictures. There are no packages to download.

| Folder | |
|---|---|
| `TolehKit/Sources/TolehCore/` | The thinking, without any pictures: directions, camera moves, projects, the camera's file format, lens calibration, steadying, choosing shots, beats and volume |
| `TolehKit/Sources/TolehMedia/` | Pictures and sound: opening footage, stitching and drawing, playing, exporting, watching, listening, following |
| `TolehKit/Tests/` | The tests, with a make-believe camera that writes files whose contents are known exactly |
| `Toleh/` | The app's windows, and its icon (`AppIcon.icon` opens in Icon Composer, which comes with Xcode) |
| `scripts/` | Building, testing, converting the model that finds beats |

People, faces, animals, scenery and sounds are recognised by Apple's own frameworks (Vision and SoundAnalysis). Beats are found by [Beat This!](https://github.com/CPJKU/beat_this).

```
scripts/test.sh                                   # all the tests
TOLEH_SAMPLE=/path/to/a.insv scripts/test.sh      # and with a real recording, which is only read
```

Please keep footage and your own songs out of this folder. `.gitignore` leaves the usual kinds of files out.

## Credits and licences

- **The code** is under the [MIT licence](LICENSE).
- **The songs** are by HoliznaCC0, Loyalty Freak Music (also as Komiku and Monplaisir), Ondrosik, Kevin MacLeod and Bryan Teoh, who gave them to the public domain. [About.txt](TolehKit/Sources/TolehMedia/Resources/Songs/About.txt) says where each one is from.
- **The model that finds beats** is the small version of Beat This! by Francesco Foscarin, Jan Schlüter and Gerhard Widmer (ISMIR 2024), under the [MIT licence](TolehKit/Sources/TolehMedia/Resources/Beats.txt).
- **How the camera's files are built** was worked out by [telemetry-parser](https://github.com/AdrianEddy/telemetry-parser) and [video-types](https://crates.io/crates/video-types) (both MIT or Apache 2.0). The code here was written from scratch.
- **The pictures** show two still panoramas in the public domain (CC0): [Flamingo Pan](https://commons.wikimedia.org/wiki/File:Flamingo_pan_%E2%80%93_Panorama_%28Dimitrios_Savva_and_Jarod_Guest_via_Poly_Haven%29.jpg) by Dimitrios Savva and Jarod Guest, and [Gloucester Cathedral cloister](https://commons.wikimedia.org/wiki/File:Gloucester_Cathedral_cloister,_spherical_panorama,_November_2026.jpg).
- **The intro** shows four panoramas from [Poly Haven](https://polyhaven.com/license), all CC0: [Shanghai Bund](https://polyhaven.com/a/shanghai_bund), [Cape Hill](https://polyhaven.com/a/cape_hill), [Rainforest Trail](https://polyhaven.com/a/rainforest_trail) and [The Sky Is On Fire](https://polyhaven.com/a/the_sky_is_on_fire). The song is *Trip Up North* by Bryan Teoh, one of those that come with the app.

The code, the tests and this page were written with Claude, an AI by Anthropic. A person decides what the app should do and tries it on real footage.

Toleh is a personal project, shared as it is. It isn't made or supported by Insta360. Insta360 is a trademark of its owner.
