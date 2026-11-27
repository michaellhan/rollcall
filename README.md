# Rollcall

A personal iPhone app that knows your whole camera roll. It indexes every photo (time, place, what's in it),
keeps up as new photos come in, and lets you ask anything: "where was I on March 3?", "what did I eat in
Boston last month?", "show me every sunset from the summer".

Built only for my own phone (free Apple ID, no App Store).

## Status

Step 1 works: the app indexes every photo's date, place and type into an on-device SQLite file, names the
places, and shows a timeline of days. Each day opens to a map of where you went and your stops in order, each
with its photos.

Steps 2 and 3 are built. With your own Anthropic API key pasted into the app (Descriptions → Describe
photos), it sends each camera photo, shrunk to 768 px, to Claude for a caption, tags, food, setting, venue
and visible text, either live or overnight through Anthropic's batch service at half price, and shows what
it has spent and what the rest will cost. Screenshots are read on the phone with Vision for free. Food photos
get the nearest restaurant from Apple Maps. Search (top of the home screen) matches descriptions, food,
restaurants, screenshot text and place names, and **Ask about your photos** is a chat where Claude searches the
index with tools and answers with the photos inline.

## Plan

1. **Index (free, on the phone). Done.** Read every photo's date, GPS location and type (photo, video,
   screenshot, selfie) into a local database. Turn locations into place names, grouping nearby photos so
   the geocoder isn't called once per photo.
   This alone answers "where was I on X".
2. **Describe (Claude). Done.** Send each camera photo, shrunk, to Claude for a short description and tags
   (food, people, place type, objects); for food photos, look up the restaurant at that spot. Read
   screenshot text on the phone with Vision instead. Runs as a
   long first pass while the app is open and charging, or overnight as half-price batches, then only on new
   photos. The restaurant is the nearest food place on Apple Maps within 60 m (skipped for home cooking).
3. **Ask (Claude + tools). Done.** A chat screen where Claude searches the local index by date, place and
   description, and answers with the matching photos inline. Only text (questions, descriptions, dates,
   place names) goes to Anthropic here, never images. Chats are saved on the phone (History, or Recent chats
   on an empty chat) and can be carried on later.
4. **Keep up.** Pick up new, edited and deleted photos each time the app opens (done as part of step 1).

Everything (index, descriptions, chats) lives in the app's own storage, so rebuilding from Xcode keeps it;
deleting the app erases it. With a free Apple ID there's no iCloud sync for the index; the API key alone
syncs to other devices through iCloud Keychain.

Known limits: Photos' People names aren't available to apps; iCloud-only photos have to be downloaded at
small size first; iOS won't run the first pass for hours in the background. Days and times use the phone's
current time zone, so a trip abroad shows home-time clock times (fixable later by reading each photo's EXIF
time-zone offset).

## Setup

1. Install Xcode from the App Store, open it once to install the iOS platform, then point the command-line
   tools at it: `sudo xcode-select -s /Applications/Xcode.app`.
2. `brew install xcodegen`, then `xcodegen generate` in this folder to make `Rollcall.xcodeproj`
   (the project is defined in `project.yml`; regenerate after adding files).
3. Open `Rollcall.xcodeproj`, choose your iPhone, set Signing to your Apple ID team, and Run.
   Free-account installs expire after 7 days: plug in and Run again.
