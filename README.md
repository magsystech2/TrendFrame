# TrendFrame

One photo → one trending motion template → a vertical 9:16 video ready for TikTok, Reels and WhatsApp.

SwiftUI · Swift Concurrency · SwiftData · iOS 17+ · no third-party dependencies · no network calls.

## Run it in the Simulator

1. Install **Xcode 16 or newer** from the Mac App Store and open it once to install the iOS Simulator runtime.
2. Open **`TrendFrame.xcodeproj`** (it's in the same folder as this README).
3. Select the **TrendFrame** scheme and an **iPhone 16 Pro** simulator. Any iPhone simulator running iOS 17 or later
   works. If iPhone 16 Pro isn't in the list, add it under *Window → Devices and Simulators* or pick a newer iPhone.
4. Press **⌘R**.

Signing: the Simulator needs no team. To run on a real iPhone, pick your team under
*Target → Signing & Capabilities* and change the bundle id (`com.example.TrendFrame`).

From the command line (run in this folder; use any simulator name from `xcrun simctl list devices`):

```bash
xcodebuild -project TrendFrame.xcodeproj -scheme TrendFrame \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build build
xcrun simctl boot "iPhone 16 Pro"
open -a Simulator
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/TrendFrame.app
xcrun simctl launch booted com.example.TrendFrame
```

### Things to try

| What | How |
|---|---|
| Full flow | Create → pick a template → **Library** (the Simulator ships with sample photos) or **Sample** → **Generate Video** |
| Same photo, new template | Go back and open another template. Your photo comes with you; the circle button next to Generate changes it |
| Pause the video | Tap the video on the result screen |
| Share | Tap TikTok / Instagram / WhatsApp / More. In V1 each opens the system share sheet, where you pick the app |
| Save to Photos | Asks for add-only access. If you said no, the button takes you to Settings |
| Cancel | Tap Cancel while it's generating: nothing is saved and the free video isn't used up |
| History persists | Generate a clip, stop the app in Xcode, run again → History tab |
| Delete a clip | Long-press it in History → Delete… (asks first), or the trash button on its detail screen |
| Free limit + paywall | Generate 3 clips; the 4th opens the paywall. The count resets at midnight, even if the app stays open |
| Pro | Paywall → Continue (simulated, no charge), or Settings → Developer → *Simulate Pro* (Debug builds). Upgrading from a result screen offers **Export again in 4K, no watermark** |
| Reset the daily count | Settings → Developer → *Reset today's free videos* (Debug builds) |
| Onboarding again | Settings → Replay Intro |

The Camera button is enabled only when iOS reports a camera, so it is dimmed in Simulators that have none.

## How it works

```
TrendFrame/
├─ App/                      Entry point, tab shell, AppModel (entitlements, quota, prefs)
├─ Features/
│  ├─ Onboarding/            2-step intro
│  ├─ Templates/             Gallery, cards, detail + photo picking, camera wrapper
│  ├─ Generation/            Service protocol + mock, view model, progress + result screens
│  ├─ History/               SwiftData-backed grid + clip detail
│  ├─ Paywall/               Simulated Pro purchase (weekly / monthly / yearly)
│  └─ Settings/
├─ Shared/
│  ├─ Models/                MotionTemplate, MotionStyle, TemplateCatalog (12 mock templates), Clip (@Model), plans
│  ├─ Components/            MotionPreview, SafeZoneOverlay, LoopingPlayerView, ShareRow, design system
│  └─ Services/              VideoRenderer (AVAssetWriter), SampleArtwork, ImageLoader, ClipStorage
└─ Assets.xcassets           App icon + accent color
```

- **One source of motion.** `MotionStyle.frame(at:)` returns scale / offset / rotation / flash for a time `t`.
  The SwiftUI live preview and the video encoder both use it, so the preview matches the export.
- **The mock pipeline makes real videos.** `MockGenerationService` simulates a 4–8 s cloud job (4–5 s on the
  Pro "priority queue") while `VideoRenderer` encodes an actual H.264 MP4: aspect-fill crop to 9:16, the motion,
  a vignette, and a watermark on the free plan, placed inside the safe zone so TikTok's buttons don't cover it.
  Free output is 1080×1920. Buying Pro switches exports to 4K (2160×3840); Settings → Resolution switches back.
- **No half-finished files.** The encoder writes to a temporary file, which moves into `Documents/Clips` only when
  the job succeeds. Cancel and failures delete it, and a sweep at launch removes anything a killed app left behind.
- **Leaving the app mid-render.** Generation asks iOS for background time to finish. If iOS suspends it anyway, the
  job restarts on its own when you come back.
- **History** is a SwiftData `Clip` model that stores file *names*, not paths, so the files survive the app's
  container path changing between launches.
- **Quota.** `AppModel` counts successful generations per calendar day in UserDefaults (3/day free). It also
  refreshes at midnight and when the clock or time zone changes.
- **Accessibility.** VoiceOver labels on cards, chips and the player; 44 pt touch targets; videos start paused when
  Reduce Motion is on or *Auto-Play Video Previews* is off; the brand red behind white text is #E11D48 (4.7:1 contrast).
- **Thumbnails** are drawn procedurally, so there are no image assets to manage and the app works with an empty photo library.

## Plugging in real services later

| Replace | With |
|---|---|
| `MockGenerationService` | A `VideoGenerationService` that uploads to Supabase Storage, inserts a job row, calls Kling/Seedance from an Edge Function, streams job status as `.progress` events, then downloads the MP4 and emits `.completed`. Nothing in the UI changes. |
| `TemplateCatalog.all` | A fetch from a `templates` table (`MotionTemplate` is already `Codable`). Map each `MotionStyle` to a model prompt or preset. |
| `PaywallView.purchase()` / `AppModel.isPro` | StoreKit 2 (`Product.products(for:)` with `SubscriptionPlan.productID`, plus `Transaction.currentEntitlements`). |
| `ShareRow` destinations | TikTok OpenSDK / Instagram sharing APIs for direct posting. V1 opens the system share sheet from every tile, which already lists those apps. |

## What has been tested

- **Xcode and the iOS Simulator.** The project builds in Xcode 27.3 with no warnings from the app's code and runs
  on an iPhone 18 Pro simulator (iOS 27.3). Walked through by hand: onboarding, the gallery, template detail, picking
  a library photo with the system photo picker, generating a video (1080×1920 with the watermark), the share sheet,
  Save to Photos (permission prompt, then saved), History, Settings and the paywall. History, the free-video count
  and the onboarding flag all survived relaunching the app.
- **Automated runtime checks.** A Mac Catalyst test build of the same sources ran the real screens and the real
  generation pipeline. 35 checks pass: the daily quota and midnight reset, 1080p and 4K output at 9:16, the
  watermark on and off, cancel leaving nothing behind, history surviving a relaunch, and leftover files being cleaned
  up. Screenshots were taken at iPhone 16 Pro and iPhone SE sizes, in light and dark mode.
- **iOS 17 compile check.** Every source file typechecks for iOS 17 with no errors or warnings.

Not covered yet: running on iOS 17 or 18 (only the iOS 27.3 Simulator was installed, so older versions were checked
at compile time only), taking a photo with the camera, Dynamic Type at runtime, and background behavior on a real
device.
