# TrendFrame

One photo → one trending motion template → a vertical 9:16 video ready for TikTok, Reels and WhatsApp. Or several
photos, clips and a few words → one of 16 photo sets.

SwiftUI · Swift Concurrency · SwiftData · iOS 17+ · no third-party code · one bundled third-party model (DDColor, see below) · no network calls.

## Run it in the Simulator

1. Install **Xcode 16 or newer** from the Mac App Store and open it once to install the iOS Simulator runtime.
2. Open **`TrendFrame.xcodeproj`** (it's in the same folder as this README).
3. Select the **TrendFrame** scheme and an **iPhone 16 Pro** simulator. Any iPhone simulator running iOS 17 or later
   works. If iPhone 16 Pro isn't in the list, add it under *Window → Devices and Simulators* or pick a newer iPhone.
4. Press **⌘R**.

Signing: the Simulator needs no team. To run on a real iPhone, pick your team under
*Target → Signing & Capabilities*. The bundle id is `com.magsystech2.trendframe`.

From the command line (run in this folder; use any simulator name from `xcrun simctl list devices`):

```bash
xcodebuild -project TrendFrame.xcodeproj -scheme TrendFrame \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build build
xcrun simctl boot "iPhone 16 Pro"
open -a Simulator
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/TrendFrame.app
xcrun simctl launch booted com.magsystech2.trendframe
```

### Things to try

| What | How |
|---|---|
| Full flow | Create → pick a template → **Library** (the Simulator ships with sample photos) or **Sample** → **Generate Video** |
| Frame the photo | On the template screen, drag the preview to move your photo and pinch to zoom before you generate. **Reset** (top right of the preview) goes back to the automatic crop. A vertical drag that starts on the preview moves the photo, so scroll the page from anywhere else |
| Free and Pro templates | 4 templates are free (Instant Print, Orbit, Glow Up, The Reveal). The other 12 show a lock: you can open one and watch its preview, but **Unlock with Pro** replaces the photo buttons until you subscribe. Set `is_free` in `templates.json` to change which are free. Settings → Developer → *Simulate Pro* off shows the free view |
| AI Studio | Hidden for launch: there is no AI tab. The simulated studio (photo + prompt; `AIPromptMatcher` picks the closest template and the on-device renderer makes the clip) is still in the code: set `AIStudioAvailability.isLive = true` to bring the tab back once it is real AI |
| Paywall plans | Weekly **$2.49 with a 3-day free trial** (selected first), Monthly $4.99 with **the first month for $0.69**, Yearly $24.99 (BEST VALUE). Real subscriptions through StoreKit 2 (`PurchaseStore`): the paywall shows the App Store's own prices and offers, buys, restores, and keeps Pro in step with renewals and refunds. Product ids are `com.magsystech2.trendframe.pro.{weekly,monthly,yearly}`; create the same three in App Store Connect (one subscription group, with introductory offers: 3 days free on weekly, and pay as you go, $0.69 for 1 month, on monthly). An Apple Account can use one of the two. To test in Xcode, run the TrendFrame scheme: it uses `TrendFrame.storekit` (if Xcode doesn't pick it up, set it under Scheme → Run → Options → StoreKit Configuration). Debug builds with no StoreKit products fall back to a demo purchase; release builds never do. |
| First-month offer | Save a video, or share it to TikTok, Instagram or WhatsApp, and close its page: a small page offers Pro's first month for 85% less. It comes at most 3 times, 30 days apart, never together with the review request, and not for a day after something went wrong (`OfferAsk`). It shows only when the App Store has this offer for the Apple Account, with the App Store's prices. All plans, Restore Purchases, terms and privacy are on it too. Settings → Developer → *Show the first-month offer* brings it up right away (Debug builds) |
| Remote templates | The gallery can change without an App Store update. On launch (at most once an hour) the app downloads `catalog/v2/templates.json` from this repo's `main` branch (`CatalogStore.remoteURL`), checks it, saves it on the phone and swaps it in. Offline, or if the file is missing or broken, the app keeps the last good download, or the catalog bundled in the app. A downloaded file is ignored unless it has at least 6 usable templates and one free one. The file may announce the next drop with `next_refresh`, and the countdown follows it; otherwise it counts to Monday 00:00. Nothing about the person is sent: it is one plain GET. |
| Same photo, new template | Go back and open another template. Your photo comes with you; the circle button next to Generate changes it |
| Template specs | Open any template: its motion, length, intensity, what it's best for and its effects sit under the name |
| Pause the video | Tap the video on the result screen |
| Share | TikTok, Instagram and WhatsApp each save the video to Photos and open their own app; Instagram opens on the video. More opens the system share sheet |
| Save to Photos | Asks for add-only access. If you said no, the button takes you to Settings |
| Cancel | Tap Cancel while it's generating: nothing is saved and the free video isn't used up |
| History persists | Generate a clip, stop the app in Xcode, run again → History tab |
| Delete a clip | Long-press it in History → Delete… (asks first), or the trash button on its detail screen |
| Free limit + paywall | Generate 3 clips; the 4th opens the paywall. The count resets at midnight, even if the app stays open |
| Pro | Paywall → Start trial / Continue (a real purchase when the App Store has the products; a demo purchase in Debug builds without them), or Settings → Developer → *Simulate Pro* (Debug builds). Upgrading from a result screen offers **Export again in 4K, no watermark** |
| Reset the daily count | Settings → Developer → *Reset today's free videos* (Debug builds) |
| Onboarding again | Settings → Replay Intro |

Simulators have no camera, so TrendFrame leaves its camera buttons out there, or dims them. To try the camera page anyway,
put `back.jpg`, `front.jpg` and `clip1.mov` to `clip3.mov` in the app's Documents folder and start a Debug build with
`-camera.demo YES`.

## How it works

```
TrendFrame/
├─ App/                      Entry point, tab shell, AppModel (entitlements, quota, prefs)
├─ Features/
│  ├─ Onboarding/            2-step intro
│  ├─ Templates/             Gallery, cards, detail + photo picking
│  ├─ Camera/                Photos and clips, front and back at once, timer, grid, zoom, settings
│  ├─ Generation/            Service protocol + mock, view model, progress + result screens
│  ├─ History/               SwiftData-backed grid + clip detail
│  ├─ Paywall/               Simulated Pro purchase (weekly / monthly / yearly)
│  └─ Settings/
├─ Shared/
│  ├─ Models/                MotionTemplate, ModelConfig, MotionEngine, TemplateCatalog, Clip (@Model), plans
│  ├─ PhotoSets/             LineCut's 16 designs for several photos: the designs, their drawing and the video writer
│  ├─ Resources/             templates.json: the 16 templates and their model_config; retired-templates.json: ones older clips still use; TemplateSamples/ and PhotoSets/: gallery clips
│  ├─ Components/            MotionPreview, SafeZoneOverlay, LoopingPlayerView, ShareRow, design system
│  └─ Services/              VideoRenderer (AVAssetWriter), FrameComposer, GPUFrameRenderer, SamplePhoto, SampleArtwork, ImageLoader, ClipStorage
└─ Assets.xcassets           App icon, two more to test in the App Store (AppIconPhotoDrop, AppIconClapperboard) + accent color
```

- **Photo sets are code.** `PhotoSet` lists 16 designs from LineCut (3D moments, Photo dump, Recap, One day, Big words…): which
  photo shows when, how it moves and what its words do. `PhotoSetView` picks the photos (fewer than a design has places
  for repeat), sorts One day and Before & After by the time they were taken, puts faces first in People first, and plays
  a small version made from them. `PhotoSetRenderer` writes the master; looks, text and the watermark then work as for
  any clip. They are open to everyone, within the 3 free videos a day, and take photos and video clips. A clip
  shows its middle, a clip that is too short holds its last picture, and its sound is off unless you keep it.
- **3D moments** flies from photo to photo. `SetLayers` pulls each photo apart the way 3D Photo does (`SubjectLayers`, `Relief`), and
  `SetStage.flown` moves a camera through it and past whoever stands in front, into the next one. The graphics chip bends the parts
  with a small shader. iPhones before the iPhone 11 can't load it, so there the processor does the same, more slowly.
- **On the beat.** With a built-in tune, the photos of a set change on its beats and the video ends with a bar, so the tune decides how long the video
  is. `Beat.swift` looks for the whole numbers of beats closest to the set's own times: long photos change on strong beats, flights land on the first
  beat of a bar, and there is time to read. Without a tune, or with your own music, a set keeps its own times. *Quote* is one photo, so it always does.
- **From LineCut.** *From this week* and *Surprise me* (`Features/Surprise`, `PhotoSets/Surprise.swift`) choose good photos with
  Vision on the phone and make a video of them. They are the only parts that read the photo library, and they ask only when
  opened. Grain and Light (`FilmFinish.swift`), wide 16:9 sets (`PhotoSet.suitsWide`), fourteen built-in tunes (`Tune.swift`) or your own music (`MusicCard.swift`),
  photo fixes in a set (`PhotoLook.swift`), *Pick for me* (`PhotoSet.arrangement`), favorites and the full-screen
  swipe viewer (`TemplateViewer.swift`) come from there too. Both apps have their own copy.
- **Templates are data.** `Shared/Resources/templates.json` holds 16 templates. Each has a `model_config` in the
  shape a Supabase JSONB column would store: motion type, duration, camera zoom and pan, intensity, effects and beat
  sync. Only `id`, `name`, `motion_type` and a positive `duration_seconds` are required: a row that leaves out
  another key (or sends null) loads with a plain default. Unknown motion types, effects, intensities or artwork still
  decode, a broken row is skipped and logged, and an empty catalog shows a message instead of crashing, so a newer
  catalog can't break an older app.
- **One source of motion.** `MotionEngine` turns a `model_config` into scale, offset and rotation at a time `t`, and
  `FrameComposer` turns that and the effects into a list of drawing steps. The SwiftUI preview and the video encoder
  draw the same list, so the preview matches the export. Looping templates end exactly where they start. A pan or a
  zoom below 1 gets just enough extra zoom, the same on every frame, to keep the photo's edge out of view, so a row can
  use the spec's plain `zoom 1.0`. Beat templates run a whole number of beats exactly on their `bpm`.
- **Layered scenes.** 11 templates have a `scene` in their `model_config`. `SubjectLayers` cuts the subject out on
  the phone with Vision and paints in the background behind it; `SceneComposer` then moves the two apart, puts a word
  between them, or lays the photo out as a print, a photo strip or a contact sheet. In 3D Photo, Orbit and Vertigo,
  `Relief` also bends each of the two, so the ground, the walls and the sky move at their own pace. It uses the depth
  an iPhone stores in Portrait photos and most photos of people and pets, and guesses it for all others.
  `CGFrameRenderer` and `GPUFrameRenderer` draw them, the live `MotionPreview` doesn't: use `TemplateSample`
  (gallery) or `FinishedMotionPreview` (the user's photo). A photo with no clear subject still moves in 3D there
  (Vertigo only zooms), and gets a plain camera move in the others. Vision can't cut subjects out in the Simulator:
  check those on an iPhone. The gallery plays `tpl-<id>.mp4` with its still `tpl-<id>.jpg`; render both again when a
  scene changes.
- **Fast exports.** Fixed color looks, the clarity version of the photo and the focus-pull blur are made once per
  clip, wide-color camera photos are converted to 8-bit sRGB once instead of on every frame, and the GPU draws the
  frames (`GPUFrameRenderer`). When it can't, as in the background or the Simulator, `CGFrameRenderer` draws the same
  picture on several cores at once. On the Mac used for testing, drawing and encoding a clip takes 0.5–0.8 s at 1080p
  and 1.6–2.4 s at 4K, where the heaviest templates took about 11 s on the processor. The encoder sets the pace now.
- **The mock pipeline makes real videos.** `MockGenerationService` runs on the phone, with no upload, queue or
  added wait: `VideoRenderer` encodes an actual H.264 MP4: aspect-fill crop to 9:16, the template's
  motion and effects, and a watermark on the free plan, placed inside the safe zone so TikTok's buttons don't cover it.
  Free output is 1080×1920. Buying Pro switches exports to 4K (2160×3840); Settings → Resolution switches back.
- **No half-finished files.** The encoder writes to a temporary file, which moves into `Documents/Clips` only when
  the job succeeds. Cancel and failures delete it, and a sweep at launch removes anything a killed app left behind.
- **Leaving the app mid-render.** Generation asks iOS for background time to finish. If iOS suspends it anyway, the
  job restarts on its own when you come back.
- **History** is a SwiftData `Clip` model that stores file *names*, not paths, so the files survive the app's
  container path changing between launches.
- **Quota.** `AppModel` counts successful generations per calendar day in UserDefaults (3/day free). It also
  refreshes at midnight and when the clock or time zone changes. Templates carry a `credit_cost` (Orbit and Ripple in the 1.0 catalog
  cost 2), but V1 doesn't use it yet: every generation counts as one.
- **Review request.** `ReviewAsk` asks for Apple's own prompt only after 3 different clips were saved to Photos,
  never within a day of a failed render or save, then at least 120 days and 3 new saves apart. `ReviewPrompt` waits
  for the finished page to close with nothing else on screen. The counts stay on the device.
- **Accessibility.** VoiceOver labels on cards, chips and the player; 44 pt touch targets; videos start paused when
  Reduce Motion is on or *Auto-Play Video Previews* is off; the brand red behind white text is #E11D48 (4.7:1 contrast).
- **Thumbnails** use the small sample photos in `Shared/Resources/Samples` (from unsplash.com, credited in Settings), and are drawn in code if one is missing, so the app works with an empty photo library.

## Plugging in real services later

| Replace | With |
|---|---|
| `MockGenerationService` | A `VideoGenerationService` that uploads to Supabase Storage, inserts a job row, calls Kling/Seedance from an Edge Function, streams job status as `.progress` events, then downloads the MP4 and emits `.completed`. Nothing in the UI changes. |
| `TemplateCatalog.all` | A fetch from a Supabase `templates` table with the same columns as `templates.json`: `model_config` as JSONB, plus `provider_hints` and `credit_cost`. `MotionTemplate` already decodes those snake_case keys. The Edge Function turns `model_config` into each provider's prompt or camera settings. `pan_x` and `pan_y` say how far the *picture* moves (+x right, +y up), so flip their signs for camera controls that move the camera instead (the spec's "left-to-right pan" is `pan_x` −0.16). Beat templates hold round(`duration_seconds` × `bpm` / 60) beats. |
| `AIPromptMatcher` (AI tab) | The backend call: send the prompt, the photo and `AIVideoModel.provider` to the Edge Function, then stream progress as `.progress` events like any other generation. `AIVideoModel.credits` is what a clip would cost; `GenerationRequest` doesn't carry the prompt yet, so add it there when the provider path exists. |
| `PurchaseStore` / `AppModel.setSubscription` | Already StoreKit 2. Before launch, create the products in App Store Connect, add a server-side check (App Store Server Notifications) only if you later sell things the device alone can't enforce. |
| `ShareTarget` | TikTok OpenSDK / Instagram sharing APIs for direct posting; both need a registered developer app. Today `ShareTarget` saves the video to Photos and opens the app. |

## Text, looks, Restore and Colorize

- **Text options.** Add text to a clip with 6 styles (Clean, Bold, Outline, Label, Neon, Classic), 8 colors, 3
  placements (Top, Middle, Bottom) and 5 animations (None, Fade, Rise, Pop, Typewriter). The preview and the export
  draw the same frames.
- **Looks.** Original, **B&W** and **Old photo** (an aged print: soft glow, faded edges, a crack and specks).
- **Restore and Colorize** (the Photo card on the template screen). Both run on the device, are free and need no
  network.
  - Restore fixes faded, dusty or scratched prints. Colorize is offered only for black-and-white and single-tone
    (sepia) photos, so it never replaces the colors of a color photo.
  - Colorize runs **DDColor-tiny** (`DDColorTiny.mlpackage`, 56 MB, Core ML, 8-bit palettized weights, iOS 17+). Xcode
    compiles it into the app, so the app grows by about 56 MB. It lives in `TrendFrame/Shared/Services/Photo/Colorize/`.
  - Memory: about 1.2 GB peak on the GPU and about 0.5 GB on the CPU (measured on a Mac; not measured on an iPhone).
    The app uses the GPU when at least 1.5 GB is available and the CPU otherwise, retries once on the CPU if a GPU
    prediction fails, and frees the model when it goes to the background or gets a memory warning. Expect Colorize to
    be tight on 3 GB and 4 GB iPhones.
  - **The colors are an AI guess**, not the photo's real colors. Skin tones tend toward orange, and clothes and
    flowers can come out wrong. Photos wider than 1.5:1 are padded before the model sees them.

### Attribution and license

Colorize uses DDColor-tiny: Kang, Yang, Ouyang, Ren, Li and Xie, "DDColor: Towards Photo-Realistic Image Colorization
via Dual Decoders", ICCV 2023. Code: https://github.com/piddnad/DDColor (commit 2adb63f2). Weights:
https://huggingface.co/piddnad/ddcolor_paper_tiny (commit cf9fd99c). Both are Apache License 2.0. TrendFrame
converted the model to Core ML and compressed it (NOTICE lists the changes). The license and the notice are in
`TrendFrame/Shared/Resources/Licenses/DDColor-LICENSE.txt` and `DDColor-NOTICE.txt`, and the app shows them under
**Settings → Acknowledgements**.

## Running the tests

The repo has no test target. The test programs and the Mac Catalyst harness live in a scratch folder **outside this
repo** and are not part of it. Each test program compiles the app's own source files with `swiftc` and runs on the
Mac: for example one for the photo screen's state machine (239 checks), one for Colorize with the real model (54
checks) and an iOS 17 typecheck of the whole app. Ask whoever handed you this project for that folder. To check the
build yourself, use the `xcodebuild` command above; it must finish with 0 errors, and the built app must contain
`DDColorTiny.mlmodelc`.

## What has been tested

- **Xcode and the iOS Simulator.** The project builds in Xcode 27.3 with no warnings from the app's code and runs
  on an iPhone 18 Pro simulator (iOS 27.3). Walked through by hand: onboarding, the gallery, template detail, picking
  a library photo with the system photo picker, generating a video (1080×1920 with the watermark), the share sheet,
  Save to Photos (permission prompt, then saved), History, Settings and the paywall. History, the free-video count
  and the onboarding flag all survived relaunching the app.
- **The 16 photo sets.** A Mac test program built from the app's own sources draws each one and compares it with
  LineCut's sample: same length, same moves. It also draws each with one photo and no words, and with very wide and very
  tall photos and long lines. In the Simulator: real videos of Photo dump and One day, the photo picker, and light, dark
  and the largest text size.
- **The 21 templates of 1.0.** A test program built from the app's own sources decodes the catalog and checks that unknown
  values decode and a broken row is skipped. It checks that no frame of any template leaves an edge of the video
  uncovered and that looping templates line up where they loop, and it exports every template at 1080p and the three
  heaviest at 4K. Fifteen more checks cover the code review's fixes, among them rows with missing keys, pans in spec
  form, tempo, flashes on motion without a beat, clarity that builds, the focus pull, the 8-bit bake and frame counts.
  In the Simulator: the gallery, the template specs in light and dark mode, and a 4K Beat Drop export.
- **Automated runtime checks.** A Mac Catalyst test build of the same sources ran the real screens and the real
  generation pipeline. 35 checks pass, re-run after the template change: the daily quota and midnight reset, 1080p
  and 4K output at 9:16, the watermark on and off, cancel leaving nothing behind, history surviving a relaunch, and
  leftover files being cleaned up. Screenshots were taken at iPhone 16 Pro and iPhone SE sizes, in light and dark mode.
- **iOS 17 compile check.** Every source file typechecks for iOS 17 with no errors or warnings.

- **Colorize with the real model.** The bundled model builds into the iOS Simulator app (the compiled model is
  byte-identical to the converted one), and a Mac test program runs it end to end.

**Not tested:**
- A real iPhone: Colorize speed and memory, the GPU-to-CPU fallback, background behavior and export speed. Drawing a 4K
  frame on the processor took an iPhone 15 Pro Max about 0.4 s, from a screen recording. On its GPU it isn't timed yet.
- iOS 17 and iOS 18 at runtime (only the iOS 27.3 Simulator was installed; older versions were checked at compile
  time only).
- The real cameras, their light and their sound. The Simulator has none; the camera page was tried with stand-in pictures.
- Dynamic Type at runtime, including the Acknowledgements screen.
- VoiceOver.

## Before App Store submission

- [ ] Run `git lfs pull` before archiving. The build stops if the Colorize model is only a placeholder.
- [ ] Merge to `main` before a version goes on sale, so its catalog is there: 1.0 reads `catalog/templates.json`, 1.1 reads `catalog/v2/templates.json`. Until then the download gets a 404 and the app uses its built-in templates. Set `next_refresh` only when a drop is really coming: that is what shows the countdown.
- [ ] Create the 3 subscriptions in App Store Connect (ids above), with the 3-day free offer on weekly and the $0.69 first month on monthly, and attach them to the app version.
- [ ] Publish the privacy and support pages at `magsystech.com/trendframe/privacy` and `/support` (`AppLinks`) and check that both links open; `AppLinks.terms` uses Apple's standard license agreement.
- [ ] Pick your team in Xcode (Signing & Capabilities). The bundle id is `com.magsystech2.trendframe`. The privacy manifest (`PrivacyInfo.xcprivacy`) declares no tracking and no data collection, plus the required-reason APIs the code uses.
- [ ] Fill in App Privacy in App Store Connect: photos are processed on the device and never leave it.
- [ ] App Privacy: the app makes one request to raw.githubusercontent.com for the template catalog and sends nothing about the person, so answers stay "no data collected". If you move the catalog elsewhere, update `CatalogStore.remoteURL`.
- [ ] Add analytics and crash reporting if you want them (neither is in the app yet).
- [ ] Test a sandbox purchase, a restore, and a cancel on a real iPhone.

## Changing this week's trends

1. Edit `catalog/v2/templates.json` (flip `is_trending` / `is_new`, reorder rows, add or retire templates, set `next_refresh`, bump `updated_at`).
2. Run `python3 catalog/validate.py`. The app ignores a bad file rather than breaking, so a mistake would otherwise just look like "my change didn't show up".
3. Commit and push to `main`. GitHub serves the file with a short cache, so installed apps pick it up within about an hour of being opened.

Good to know:
- `catalog/templates.json` is what version 1.0 reads. It can't draw layered scenes, so leave that file as it is.
- The template at the top of the home page is drawn at random on each visit, from the ones the user can make.
- New rows may use a `motion_type` older apps don't know: they play it as a plain eased move. Add an app update first if the look matters.
- A template removed from the hosted file disappears from the gallery, but clips already made with it keep working if it is in the bundled `templates.json` or `retired-templates.json`. Move a row there when you retire it.
- `catalog/v2/templates.json` is a separate file from the bundled `TrendFrame/Shared/Resources/templates.json` (the offline fallback). Copy changes across when you ship an app update.
- Testing without GitHub: run a debug build with `TF_CATALOG_URL=http://127.0.0.1:8765/templates.json` set, with a local `python3 -m http.server 8765` serving a catalog file.

