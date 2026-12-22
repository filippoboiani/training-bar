# Training Bar

A menu bar app for macOS that shows your Strava training at a glance:

- **Today:** your activities and what to do next, from your form.
- **Week:** ride and other time per day. Arrows go back to earlier weeks. Hover a day for its activities.
- **Training load:** fitness (42-day load), fatigue (7-day load) and form, with an explanation and advice.
- **Year on year:** ride hours this year against the last two years.
- **Power bests:** best 1, 2, 5, 10, 20 and 60 minutes of each year, from rides with a power meter.

Your data stays on your Mac. The app talks only to Strava.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="Training Bar panel with demo data: today, last week, training load, year-on-year ride hours and power bests" width="460">
</picture>

The screenshot uses demo data. Make it again with `./build.sh` and `"build/Training Bar.app/Contents/MacOS/TrainingBar" --snapshot docs/screenshot-light.png` (add `dark` for the dark one).

## Install

Run this in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/filippoboiani/training-bar/main/install.sh | bash
```

It builds the app on your Mac and puts it in Applications (or `~/Applications` if you cannot write to Applications), then opens it. Because it is built on your Mac, macOS opens it without a warning. Run it again to update.

Needs macOS 14 (Sonoma) or later and the Xcode command line tools. If they are missing, the installer tells you to run `xcode-select --install`.

To remove the app, its Keychain item and its cached data:

```bash
curl -fsSL https://raw.githubusercontent.com/filippoboiani/training-bar/main/install.sh | bash -s -- --uninstall
```

From a clone, `bash install.sh` builds from that folder.

## Connect Strava

Strava asks each user of a personal app like this to make a free API app:

1. Open <https://www.strava.com/settings/api> and create an app. Any name, category and website work.
2. Set **Authorization Callback Domain** to `127.0.0.1`.
3. In Training Bar, paste the **Client ID** and **Client Secret** and click **Connect**. Approve in the browser.

The first update reads activities from 1 January two years ago. Power bests need one Strava request per ride, so the app reads 40 rides each update, every 15 minutes, to stay under Strava's limit of 100 requests per 15 minutes.

## Settings

- **FTP** and **threshold heart rate** set the training load. Empty means automatic: 95% of your best 20 minutes in the last 6 months, and 90% of your highest heart rates of the last year.
- **Open at login** works with the app in Applications.
- **Disconnect** removes the sign-in from your Keychain and the cached activities from your Mac.

## Privacy

- The Client Secret and the Strava tokens are in your Keychain, item "Training Bar".
- Activities are cached in `~/Library/Application Support/Training Bar/cache.json`.
- During sign-in, the app listens on 127.0.0.1 only, on a random port, for Strava's redirect. It stops after the sign-in.

## Build

```bash
./build.sh
```

This makes `build/Training Bar.app` (Apple silicon and Intel) and `build/TrainingBar.zip`, and runs the self-test. Other checks:

```bash
"build/Training Bar.app/Contents/MacOS/TrainingBar" --selftest
"build/Training Bar.app/Contents/MacOS/TrainingBar" --snapshot demo.png [dark] [connect]
```

`--snapshot` renders the panel with demo data, or the Connect screen, to an image.

## Publish without the Gatekeeper warning

You need an Apple Developer account. Sign and notarize:

```bash
BUNDLE_ID=com.yourname.trainingbar SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
xcrun notarytool submit build/TrainingBar.zip --keychain-profile <profile> --wait
xcrun stapler staple "build/Training Bar.app"
```

Then zip the app again with `ditto -c -k --keepParent "build/Training Bar.app" build/TrainingBar.zip`.

## Limits

- Training load is an estimate: from power on rides with a power meter, else from heart rate, else 30 per hour.
- Strava does not give power bests directly, so the app computes them from each ride's power stream.
- Not affiliated with Strava. Data from Strava's API: "Powered by Strava".
