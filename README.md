# ReleaseWatch

A macOS menu bar app that watches YTS and notifies you when something you want is added:

- **Filter sets:** every new release that matches a quality, source, genre, rating, language, year or search.
- **Movies:** one movie in the quality you want, even if it isn't on YTS yet.

Each one has its own check frequency. The app only notifies and links to the movie's page; it doesn't download anything.

## Requirements

- macOS 14 or later
- Xcode, with its license accepted: open Xcode once and click **Agree**, or run `sudo xcodebuild -license`

## Build and install

```sh
./install.sh
```

This installs `~/Applications/ReleaseWatch.app`, replacing any copy that is running. Run it again to update; your data is kept. The app is signed for this Mac only, so it isn't meant to be copied to other Macs.

## First run

1. Open ReleaseWatch. Its icon appears in the Dock and in the menu bar. Closing the window doesn't stop the checks; quitting does.
2. Click **+** and choose **New Filter Set…** or **Add Movie…**. For a movie that isn't on YTS yet, paste the link to its IMDb page.
3. Allow notifications when macOS asks. If you missed the prompt, use **Notifications Are Off…** in the menu.
4. Turn on **Start at Login and After a Crash** in the menu, so checks continue after a restart or a crash.

## How checking works

- **Frequency:** every 1, 3, 6 or 12 hours, every day at a set time, or only when you check. A check missed while the Mac was asleep, offline or the app was closed runs soon afterwards. A failed check is tried again after an hour, or 30 minutes for hourly checks.
- **Filter sets:** the first check lists what is already there without notifying. After that, each matching release notifies once, so a movie can notify again when another quality arrives. If more than three movies match in one check, you get one summary. Changing the filters starts over the same way.
- **Movies:** checks stop once a wanted quality is found, and the movie moves to **Found**. **Watch Again** looks for the next matching release.
- **Ratings and languages** are often missing in a movie's first hours. Filters that use them notify once the site has the value and it matches.

### Where the data comes from

| | [API](https://yts.pw/api) | [RSS feed](https://yts.pw/rss-guide) |
|---|---|---|
| Order | When the movie was first added | Latest release of any quality |
| Size | Everything, 50 per page | 15 movies |
| Used for | New movies, watched movies, searches | New qualities of older movies |

A filter set uses both, because a new quality of an older movie doesn't move it up in the API's list, and no sort order changes that.

When the feed can't be read, or may have moved on since the last check, the app reads the API's list back about 100 days instead. That can take 50 requests and a minute, so it runs at most once a day per filter set.

Requests are at least a second apart, and a request to slow down pauses all checks.

### Known limits

- When the feed has a gap, a new quality of a movie added more than about 100 days ago can be missed. The feed covers about 7 hours with wide filters and days with narrow ones, so a shorter interval or narrower filters avoid this.
- Without **Start at Login and After a Crash**, nothing restarts the app.

## Staying open

With **Start at Login and After a Crash** on, macOS opens the app at login and also runs a short check every 5 minutes (`~/Library/LaunchAgents/com.pronesti.ReleaseWatch.reopen.plist`). If the app crashed or was force quit, it is reopened with its window closed. **Quit ReleaseWatch** keeps it closed until the next login. Turn the setting off before deleting the app, so that the check is removed too.

## Where data is kept

`~/Library/Application Support/ReleaseWatch/releases.sqlite`. Check history is kept for 30 days. Removing a filter set or movie deletes its releases and history.

## If the site moves

YTS has changed addresses before. To use new ones without rebuilding, run these and reopen the app:

```sh
defaults write com.pronesti.ReleaseWatch apiAddress "https://movies-api.accel.li/api/v2/"
defaults write com.pronesti.ReleaseWatch feedAddress "https://atlas.rssly.org/feed"
```

## Development

- `Sources/ReleaseWatchCore`: schedule, API, feed, matching and storage. `App/ReleaseWatch`: the SwiftUI app.
- `swift test` runs the tests without the network. `LIVE=1 swift test --filter Live` also calls the real service.
- To try a build safely, give it its own bundle ID (`PRODUCT_BUNDLE_IDENTIFIER=…` with `xcodebuild`) and data folder: `open -n ReleaseWatch.app --args -dataFolder /tmp/copy`.
