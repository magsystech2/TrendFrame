# TrendFrame 1.1: new templates, music and a camera

Version 1.1 has been filled in at App Store Connect since December 30, 2026, as a draft: the texts and pictures below, the review notes and build 7. It has not been sent for review. Like 1.0, it goes on sale by itself once Apple approves it.

The name and the subtitle stay as in 1.0.

**What's New** (1,403 of 4,000 characters)

> Fly from photo to photo in 3D: 3D moments is a new photo set, and it's free. Orbit now moves a single photo in depth too, so what is near slides past what is far. With TrendFrame Pro, 3D Photo does the same, and so do Vertigo and Beat Drop when someone or something stands out in front.
>
> Seven more new templates for one photo. Instant Print is free. Photobooth, Cover Story, Flash On, Color Pop, Super 8 and Contact Sheet come with Pro. There are 16 now instead of 21, because older ones that looked alike are gone. Clips you made with them still open.
>
> Fourteen tunes are built in now, six of them with a South Indian feel. Tap one to hear it and add it to your video. In a photo set, your photos and clips then change on its beat. You can still use your own music from Files.
>
> TrendFrame has its own camera now. Open it at the top of Create, take a few photos or film a few clips, tap Done, and your video is ready to make. It has a timer, a grid, zoom and a light, and on most iPhones it films with the front and back camera at once.
>
> Also: with Pro, 4K videos from one photo are ready sooner. The words in Birthday, Holiday, One day, List and Product stay clear of the buttons social apps put on top. Photos you hide from Surprise me stay hidden, look-alikes included. When a photo can't be opened, the app says why and what to do. And on smaller iPhones, Make it shows as soon as you open the app.

**Description** (1,745 of 4,000)

> Turn one photo, a whole set, or your own videos into one video that's ready to share.
>
> Pick a motion template, choose a photo and make your video. Drag and pinch the preview to frame it first.
>
> - Fly from photo to photo in 3D with 3D moments, or make a single photo move in depth with Orbit. Both are free.
> - Put several photos and clips in one video with photo sets such as Photo dump, Recap, One day and Before & After
> - Take photos and clips with the built-in camera, front and back at once on most iPhones
> - Add one of 14 built-in tunes or your own music from Files. With a built-in tune, the photos in a photo set change on its beat.
> - Let TrendFrame make a video from this week's photos, or from a day it picks, if you allow access to Photos
> - Make Recap, Film cuts, Photo dump and Story text tall (9:16) or wide (16:9)
> - Add text with six styles and four animations
> - Choose a look: Original, B&W or Old photo, with film grain and a warm light if you like
> - Restore faded or scratched prints, and add color to black-and-white photos. The colors are an AI guess, not the photo's real colors.
> - Your photos are chosen and edited on your iPhone, and never uploaded
> - Save to Photos, go on to your social apps, or use the share sheet
>
> Free: 4 of the 16 templates for one photo (Instant Print, Orbit, Glow Up and The Reveal), all 16 photo sets, 3 videos a day, 1080p with a watermark.
>
> TrendFrame Pro (subscription): all 16 templates, among them 3D Photo, Photobooth and Contact Sheet, plus unlimited videos, 4K and no watermark. It renews until you cancel; you can cancel in your Apple Account settings.
>
> Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
> Privacy Policy: https://magsystech.com/trendframe/privacy

**Keywords** (98 of 100)

> shorts,clip,slideshow,maker,animate,picture,editor,colorize,old,restore,story,3d effect,music,dump

**Promotional text** (170 of 170)

> Your best photos are stuck in your camera roll. Pick a few, fly from one to the next in 3D, and set it all to a tune. Made on your iPhone, with no uploads and no account.

**Pictures:** the seven in `AppStore/screenshots`, in both sizes. 1, 2, 3 and 7 are new; 4, 5 and 6 are 1.0's 3, 4 and 5, and still show the app as it is. The header picture stays.

**Review notes:** this comes first. Below it are 1.0's notes, with their part 1 (about a recording of 1.0) shortened.

> NEW IN 1.1
> - Eight new templates for one photo: 3D Photo, Photobooth, Instant Print, Cover Story, Flash On, Color Pop, Super 8 and Contact Sheet. Orbit, Vertigo and Beat Drop now move in depth (the last two need a subject in front). 13 older ones are gone (16 now, 21 before). Instant Print, Orbit, Glow Up and The Reveal are free, the others need Pro.
> - 3D moments, a new photo set. Free, like all sets.
> - A camera, opened at the top of Create. It asks for the camera, for the microphone when set to Video, and for adding to Photos after Done. What it takes is also added to Photos, unless Save to Photos is off in its settings. TrendFrame uploads nothing.
> - 14 tunes, made for our own apps without samples or songs by others. Photo sets change on their beat.
> - Monthly: first month $0.69, then $4.99 (US), for accounts that have not used an introductory offer. It is on the Pro page (Go Pro, Monthly). Without Pro it may also come up after a video is saved with Save to Photos and its page is closed, with price, renewal date, terms and Not now. At most 3 times, 30 days apart.
> Smaller changes are in What's New.

**Website, on the day 1.1 goes on sale:** publish the draft `trendframe-1.1`. It changes "21 motion templates" to "16 motion templates" "15 photo sets" to "16 photo sets", and "Your own music" to "14 tunes, or your own". Version 1.0 has 21, so not before. It also adds the microphone and the camera's photos to the privacy policy. That part goes live earlier: see below.

**Privacy policy, before 1.1 is sent for review:** the live one says the camera is used "only while you take a photo", and doesn't mention the microphone or that camera shots go to Photos. App Review reads it, so the draft's new text has to be live by then.

**TestFlight:** builds 6 (December 29, 2026) and 7 (December 30) of 1.1 are there, for testing only. Build 7 adds the first-month offer. Buying there is a test and costs nothing. The next build number is 8.

**Small things for build 8:**

- The first two cards in the template grid don't start on the same line when one has a longer description (`TemplateGalleryView`, grid items without `alignment: .top`)
- The first-month offer says "Pro", not "TrendFrame Pro", and Restore Purchases is only behind "All plans"
- VoiceOver still reads "Unlock all, plus early access", but no template is early access any more

Before sending it:

- [ ] Publish the new privacy policy (see above)
- [x] In App Store Connect, add an introductory offer to the monthly plan: pay as you go, 1 month, $0.69 (85% off $4.99). Done on December 30, 2026, in all 175 countries and regions, without an end date. In 67 of them Apple's suggested price saved less than 85% (€0.99 of €5.99), so they got a lower one (€0.89). It also counts for people who buy monthly in 1.0, which doesn't mention it. An account that used the 3 free days of weekly can't get it, and the other way round
- [ ] On an iPhone, with the app from TestFlight, save a video and close it: the offer comes up. Buy it: Apple's sheet should say $0.69 for the first month, then $4.99. In the simulator the offer came up on December 30 with Apple's own price: $0.69 today, $4.99 a month later
- [ ] Merge this version into `main`, so the app finds `catalog/v2/templates.json` there. Without it the app works, but templates can't change without an update
- [x] On an iPhone, take a photo and film a clip of a few seconds with both cameras, make videos from them and listen to the clip's sound. Tried on an iPhone on December 29: it works
- [ ] On an iPhone 17 or later, take a selfie photo and film a selfie clip: both should be upright. That selfie camera sits differently, and none has been tried yet
- [ ] There too: turn Camera off in Settings and open it again (TrendFrame should say how to turn it on), and take a call while filming (what was filmed so far should be kept)
- [ ] On an iPhone, make a 3D Photo of a person or a pet, one of a view and one from a Portrait photo. The person should stand apart from the background, without a torn edge
- [x] On an iPhone, make a video with 3D moments from six photos, some of people or pets. Add a tune: the jumps should be smooth and land on its beat. Tried on an iPhone on December 29: it feels good
- [ ] On an iPhone, time how long a video with 3D moments takes to make
- [ ] On an iPhone, make a Photo dump, a Recap and a Film cuts with a tune: photos should change on its beat, and the video should end with the music's bar
- [ ] Listen to all fourteen tunes on an iPhone, with headphones and without
- [ ] Time a 6-second 4K video from one photo on an iPhone. In 1.0 it took over a minute on an iPhone 15 Pro Max
- [ ] Make one video with a tune and one with your own song, and hear both in TikTok or Instagram
- [x] Take a new picture of the video settings, with the tunes showing, and check that no store picture shows a template that is gone. Done on December 30: the tunes, the photo sets and the photos card are new, and 3D moments has its own picture
- [x] Open a clip made in 1.0 with a template that is gone, and save it again. Tried with Heartbeat in the simulator, updating from build 5: the clip kept its name and movement, and a new look saved fine
