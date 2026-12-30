# TrendFrame launch checklist

Last tested December 26, 2026, on the iPhone 18 Pro simulator.

The TestFlight version (1.0, build 1) was also tried on a real iPhone that day, and the owner reported that it all works: the plans, a test purchase, Restore, Colorize, the camera and a 4K video. Items below that go further than that are still unticked.

## 1. On a real iPhone, with the newest build

- [x] Colorize an old black-and-white photo. It should finish without the app closing.
- [ ] Take a photo with the camera and make a video from it. Then turn Camera off in Settings and try again: TrendFrame should explain how to turn it on.
- [ ] Make a 4K video and time it. The screen should stay on until it is ready.
- [ ] Leave the app while a video is being made, then come back. It should start again by itself and finish.
- [ ] Save to Photos, and share to TikTok, Instagram and WhatsApp.
- [ ] Use Surprise me and From this week.

## 2. Test purchases (sandbox account, no real money)

- [ ] Buy weekly: 3 days free, then $2.49. Also monthly $4.99 and yearly $24.99. In 1.1, once its offer is set up: monthly costs $0.69 for the first month, then $4.99.
- [ ] Cancel at Apple's purchase sheet: nothing changes and no error shows.
- [ ] Delete the app, install it again, and choose Restore Purchases.
- [ ] Settings > Manage Subscription opens Apple's page.
- [ ] Ask to Buy, declined: Pro must stay off. Apple's test store on the Mac couldn't settle this one.
- [ ] A failed renewal with no grace period: Pro must go off. This passed when the plan ran out by itself, but not when the test forced a renewal.

## 3. Online

- [x] Publish magsystech.com/trendframe/privacy and magsystech.com/trendframe/support, and open both on a phone.
- [ ] Send a message to support@magsystech.com and check that it arrives.
- [x] The `catalog` folder is on the `main` branch, so templates can change without an app update. Version 1.0 reads `catalog/templates.json`, version 1.1 reads `catalog/v2/templates.json`, which has to be on `main` before 1.1 goes on sale.

## 4. App Store Connect

- [x] Sign the paid apps agreement, and add tax and bank details. All active.
- [x] Create the app with the ID com.magsystech2.trendframe.
- [x] Create the three plans, with the 3-day free offer on weekly. They wait in the draft submission with their group:
      com.magsystech2.trendframe.pro.weekly, .monthly and .yearly
- [x] Copy the text from `AppStore/listing.md`, and add the copyright line and age rating.
- [x] App Privacy: Data Not Collected, published on December 27.
- [x] Turn off Mac and Apple Vision Pro, which are untested.
- [x] Make the five screenshots listed in `AppStore/listing.md`.
- [x] Upload them from `AppStore/screenshots`: the large set for the largest iPhone size, the medium set for the 1206 x 2622 size.
- [x] Run `git lfs pull`, archive in Xcode and upload. Build 5 is attached to version 1.0.
- [x] Decide between build 4 and build 5. Build 5 was chosen on December 27 and uploaded the same day. It has six small fixes: a video from several clips could very rarely get stuck, Photo words opened on a black picture, some icons outgrew their buttons at the largest text size, the script "j" in Story text was cut off, the page counter covered the title of some templates, and the title inside the first card's sample ran into the card's own.
- [x] Add the header picture for the top of the store page, from `AppStore/header-3840x1646.png`. iOS 27 and later show it. The search results slot can stay empty, because the App Store uses the screenshots there.
- [ ] Try build 5 from TestFlight while Apple reviews it: it changes the app icon, the welcome screens (Settings, Replay Intro) and the Pro page.
- [x] Fill in the review contact under App Review Information: first name, last name, phone and email. The phone number has to start with + and the country code.
- [x] Press Add for Review, choose the draft submission with the three plans, and submit. Submitted on December 27, 2026 with build 5. Apple says it can take up to 48 hours. The app goes on sale by itself once it is approved.

## 5. After launch

- [ ] Test the photo drop and clapperboard icons against the photo stack, with a product page test in App Store Connect. All three are in the app from build 3.
- [ ] Music inside TrendFrame: fourteen tunes written for it, six of them with a South Indian feel, with eight new templates, as version 1.1. See `NEXT-VERSION.md`.
