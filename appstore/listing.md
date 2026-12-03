# Afterimage: App Store listing

Everything to paste into App Store Connect. Screenshots are in `screenshots/` (2880×1800; regenerate from `shot.html?n=1..4` with headless Chrome at 1440×900, scale 2).

## App information

| Field | Value |
|---|---|
| Name | Afterimage: Loop Camera ("Afterimage" alone was taken) |
| Subtitle | Stay on camera while away |
| Bundle ID | com.leohanon.Afterimage |
| SKU | afterimage-mac |
| Primary category | Photo & Video |
| Secondary category | Productivity |
| Price | Free |
| Age rating | 4+ (answer "None" to every question) |
| Copyright | 2026 Guayaba Games LLC |
| Support URL | https://leohanon.github.io/afterimage/support.html |
| Marketing URL | https://leohanon.github.io/afterimage/ |
| Privacy Policy URL | https://leohanon.github.io/afterimage/privacy.html |
| App Privacy | Data Not Collected |
| Encryption | None (ITSAppUsesNonExemptEncryption = NO is in Info.plist) |

## Promotional text

Need a moment away from a video call? Switch to a looping clip of yourself from the menu bar, then back to live, without ever turning your camera off.

## Description

Afterimage adds a camera to your Mac that shows either your live webcam or a short looping clip of yourself. Choose it once in Zoom, Google Meet, FaceTime, Teams, or any video app, then switch between Live and Loop from the menu bar whenever you need a moment away. The call never sees a camera change.

HOW IT WORKS
1. Record a 10-second loop of yourself from the menu bar, then keep it or retake it.
2. In your video app, choose Afterimage as your camera. If it isn't listed, quit the app completely and reopen it.
3. Switch between Live and Loop anytime.

TIP
For the most convincing loop, record a new one right before each call, so your lighting, clothes, and background match.

DETAILS
• Smooth loops: your clip plays forward, then backward, so it never jumps.
• Honest webcam light: your real webcam only turns on while a video app is using Afterimage, or while you're recording.
• See what you're recording: a preview with a countdown and the time left appears right under your camera, so you never glance up at the menu bar.
• Review before it goes live: watch each new loop and keep it or retake it.
• Follows your webcams: uses the one you picked whenever it's plugged in, and your Mac's own camera when it isn't.
• One loop, kept small: each new loop you keep replaces the last.
• Lives in your menu bar and can open at login.
• At a glance: the menu bar icon turns green when live and orange when looping.
• Optional keyboard shortcut to switch between Live and Loop from any app.

PRIVATE BY DESIGN
Afterimage has no accounts, no analytics, and never connects to the internet. Your video stays on your Mac.

Free and open source.

## Keywords (100 characters max)

virtual camera,webcam,loop,zoom,meet,teams,video call,meeting,away,break,remote work,facetime

## What's New (version 1.3)

• While a recording becomes a loop, the preview stays up with a "Making loop…" spinner instead of disappearing.
• The recording countdown follows the footage actually captured, and the preview can be dragged aside.

## What's New (version 1.2)

• Recording shows a preview right under your camera, with a 3-second countdown, the time left, and Stop and Cancel buttons, so you never need to glance up at the menu bar.
• Review each new loop before it goes live: Use This Loop, Retake, or Discard. Your call keeps the old loop until you choose.
• Afterimage now follows your webcams as you plug and unplug them: it uses the one you picked whenever it's connected and your Mac's own camera when it isn't. An iPhone is only used if you pick it.

## What's New (version 1.1.1)

• The menu bar icon now turns green while your call sees you live and orange while it sees your loop.
• Set an optional keyboard shortcut in Settings to switch between Live and Loop from any app. A brief on-screen badge confirms the switch, even if a full menu bar hides the icon.
• Settings now has a Live/Loop switch too.
• Fixes a blank picture right after updating Afterimage.

## What's New (version 1.1)

• The menu bar icon now turns green while your call sees you live and orange while it sees your loop.
• Set an optional keyboard shortcut in Settings to switch between Live and Loop from any app.

## What's New (version 1.0)

First release.

## App Review notes

Afterimage installs a Camera Extension (CoreMediaIO system extension) that appears as a camera named "Afterimage" in other apps. No account or sign-in is needed.

To test:
1. Open Afterimage. Its icon appears in the menu bar and a settings window opens.
2. macOS asks to approve the camera extension. Click "Approve in System Settings…" in the window, click ⓘ next to Camera Extensions, and turn on Afterimage. Allow webcam access when asked.
3. From the menu bar icon, choose "Record Loop". It records 10 seconds from the webcam and builds the loop.
4. Open FaceTime or Photo Booth and choose "Afterimage" as the camera (in FaceTime: Video menu → Afterimage).
5. From the menu bar icon, switch between "Live" (webcam passthrough) and "Loop" (the recorded clip).

The webcam is only used while another app is streaming from the Afterimage camera, or while recording. Nothing is sent over the network.
