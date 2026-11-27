# Rollcall

A personal iPhone app that knows your whole camera roll. It indexes every photo (time, place, what's in it),
keeps up as new photos come in, and lets you ask anything: "where was I on March 3?", "what did I eat in
Boston last month?", "show me every sunset from the summer".

Built only for my own phone (free Apple ID, no App Store).

## Plan

1. **Index (free, on the phone).** Read every photo's date, GPS location and type (photo, video,
   screenshot, selfie) into a local database. Turn locations into place names, grouping nearby photos so
   the geocoder isn't called once per photo; for food photos, look up the restaurant at that spot.
   This alone answers "where was I on X".
2. **Describe (Claude).** Send each camera photo, shrunk, to Claude for a short description and tags
   (food, people, place type, objects). Read screenshot text on the phone with Vision instead. Runs as a
   long first pass while the app is open and charging, then only on new photos.
3. **Ask (Claude + tools).** A chat screen where Claude searches the local index by date, place and
   description, and answers with the matching photos inline.
4. **Keep up.** Pick up new and deleted photos with PhotoKit change tokens each time the app opens.

Known limits: Photos' People names aren't available to apps; iCloud-only photos have to be downloaded at
small size first; iOS won't run the first pass for hours in the background.

## Setup

1. Install Xcode from the App Store, open it once to install the iOS platform, then point the command-line
   tools at it: `sudo xcode-select -s /Applications/Xcode.app`.
2. `brew install xcodegen`, then `xcodegen generate` in this folder to make `Rollcall.xcodeproj`
   (the project is defined in `project.yml`; regenerate after adding files).
3. Open `Rollcall.xcodeproj`, choose your iPhone, set Signing to your Apple ID team, and Run.
   Free-account installs expire after 7 days: plug in and Run again.
