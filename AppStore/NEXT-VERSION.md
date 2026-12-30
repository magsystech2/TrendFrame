# TrendFrame 1.1: new templates, music and a camera

For the App Store page, once 1.0 is out and this version is ready.

**What's New**

> Eight new one-photo templates, among them 3D Photo, Photobooth, Instant Print and Contact Sheet. 3D Photo makes a single photo move as if you were there: what is near slides past what is far. Orbit, Vertigo and Beat Drop move in depth too. And 3D moments, a new photo set, flies from photo to photo. A few templates that looked alike are gone, but clips you made with them still open.
>
> Fourteen tunes made for TrendFrame, six of them with a South Indian feel. Tap one to hear it and add it to your video. In a photo set, your photos and clips then change on its beat. You can still use your own music from Files.
>
> TrendFrame has its own camera now. Open it at the top of Create or from any template, take a few photos or film a few clips, tap Done, and your video is ready to make. It has a timer, a grid, zoom and a light, and on most iPhones it films with the front and back camera at once.
>
> Also: 4K videos from one photo are ready much sooner. The words in Birthday, Holiday, One day, List and Product stay clear of the buttons TikTok and Reels put on top. And photos you hide from Surprise me stay hidden, look-alikes included. When a photo can't be opened, the app now says why and what to do. On smaller iPhones, Make it now shows as soon as you open the app.

**Description:** change "15 photo sets, such as Photo dump" to "16 photo sets, such as 3D moments, Photo dump", and "all 15 photo sets" to "all 16 photo sets". Change "Add your own music from Files, film grain and a warm light" to "14 built-in tunes or your own music, film grain and a warm light". Add a line below the photo sets: "- Take photos and clips with the built-in camera, front and back at once on most iPhones".

**Website, on the day 1.1 goes on sale:** publish the draft `trendframe-1.1`. It changes "21 motion templates" to "16 motion templates" "15 photo sets" to "16 photo sets", and "Your own music" to "14 tunes, or your own". Version 1.0 has 21, so not before. It also adds the microphone and the camera's photos to the privacy policy: put that day's date there.

**Review notes:** add "The fourteen tunes were written for this app and belong to the developer." And: "New in 1.1 is a camera, opened with the camera button at the top of Create. It asks for the camera, and for the microphone when you switch to Video. What it takes stays on the iPhone and is also added to Photos, which can be turned off in the camera's settings."

**TestFlight:** build 6 of 1.1 is there since December 29, 2026, for testing only. Build 7 adds the first-month offer. The next build number is 8.

Before sending it:

- [x] In App Store Connect, add an introductory offer to the monthly plan: pay as you go, 1 month, $0.69 (85% off $4.99). Done on December 30, 2026, in all 175 countries and regions, without an end date. In 67 of them Apple's suggested price saved less than 85% (€0.99 of €5.99), so they got a lower one (€0.89). It also counts for people who buy monthly in 1.0, which doesn't mention it. An account that used the 3 free days of weekly can't get it, and the other way round
- [ ] On an iPhone with a sandbox account, save a video and close it: the offer comes up. Buy it: Apple's sheet should say $0.69 for the first month, then $4.99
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
- [x] Take a new picture of the video settings, with the tunes showing, and check that no store picture shows a template that is gone. The new one is number 6, "Set it to a tune". Number 2 shows the new One day, so replace it too. The other four still fit
- [x] Open a clip made in 1.0 with a template that is gone, and save it again. Tried with Heartbeat in the simulator, updating from build 5: the clip kept its name and movement, and a new look saved fine
