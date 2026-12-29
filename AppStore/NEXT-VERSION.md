# TrendFrame 1.1: new templates and music

For the App Store page, once 1.0 is out and this version is ready.

**What's New**

> Eight new one-photo templates, among them 3D Depth, Photobooth, Instant Print and Contact Sheet. Orbit, Vertigo and Beat Drop now move in real depth. A few templates that looked alike are gone, but clips you made with them still open.
>
> Fourteen tunes made for TrendFrame, six of them with a South Indian feel. Tap one to hear it and add it to your video. You can still use your own music from Files.
>
> Also: 4K videos from one photo are ready much sooner. The words in Birthday, Holiday, One day, List and Product stay clear of the buttons TikTok and Reels put on top. And photos you hide from Surprise me stay hidden, look-alikes included. When a photo can't be opened, the app now says why and what to do. On smaller iPhones, Make it now shows as soon as you open the app.

**Description:** change "Add your own music from Files, film grain and a warm light" to "14 built-in tunes or your own music, film grain and a warm light".

**Website, on the day 1.1 goes on sale:** publish the draft `trendframe-1.1`. It changes "21 motion templates" to "16 motion templates" and "Your own music" to "14 tunes, or your own". Version 1.0 has 21, so not before.

**Review notes:** add "The fourteen tunes were written for this app and belong to the developer."

Before sending it:

- [ ] Merge this version into `main`, so the app finds `catalog/v2/templates.json` there. Without it the app works, but templates can't change without an update
- [ ] Listen to all fourteen tunes on an iPhone, with headphones and without
- [ ] Time a 6-second 4K video from one photo on an iPhone. In 1.0 it took over a minute on an iPhone 15 Pro Max
- [ ] Make one video with a tune and one with your own song, and hear both in TikTok or Instagram
- [x] Take a new picture of the video settings, with the tunes showing, and check that no store picture shows a template that is gone. The new one is number 6, "Set it to a tune". Number 2 shows the new One day, so replace it too. The other four still fit
- [x] Open a clip made in 1.0 with a template that is gone, and save it again. Tried with Heartbeat in the simulator, updating from build 5: the clip kept its name and movement, and a new look saved fine
