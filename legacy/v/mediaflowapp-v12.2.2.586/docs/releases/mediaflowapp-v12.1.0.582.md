# MediaFlow 12.1.0.582

## Update right inside the app
MediaFlow now finds, downloads and installs its own updates:
- **The update popup.** When a new version is out, MediaFlow shows what's new with one button to update. It shows again on each launch until you update, and you get one notification per version.
- **Android:** downloads the update and opens Android's installer.
- **Windows (installed):** downloads the installer, updates silently and opens MediaFlow again. The portable zip opens its download instead.
- **Linux (AppImage):** downloads the new AppImage, replaces itself and opens again. The .tar.gz opens its download instead.
- **Mac:** downloads the .dmg and opens it; drag MediaFlow into Applications.
- **iPhone:** opens the release page.

Settings → **Updates** has:
- **Check** and **Update now**, with download progress.
- **Show the update popup** (on by default).
- **Update automatically** (Android).
- **How often to check:** as soon as a version is out (every 15 minutes while MediaFlow is open), every hour, every 6 hours, once a day or once a week.

## More room in the "Add title" and "Add collection" pickers
In Personal Order, the pickers that add titles or Collections (including a category's own + buttons) no longer fill half the screen with tools. Filters, sorting, view and selection now sit behind a **Tools** button next to the search box, with a badge when a filter is on. The tools stay closed until you open them, and the app remembers your choice.
