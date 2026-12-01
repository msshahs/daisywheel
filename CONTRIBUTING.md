# Contributing

Thanks for helping. A few things keep Daisywheel small and trustworthy:

- **Open an issue first** for anything bigger than a bug fix, so we can agree on the approach.
- **No network code and no new dependencies.** The app uses Apple frameworks plus the vendored libwebp encoder.
  `scripts/verify-privacy.sh` fails the build if a network entitlement or symbol shows up.
- **Never modify the original file.** Output goes to a new file; failed jobs leave nothing behind.
- **Logic goes in `DaisywheelCore`** with a test in `Tests/`. Tests create their own synthetic files.
- **Keep idle at zero.** No polling timers; check with `scripts/energy-check.sh 60`.

Before you open a pull request:

```sh
swift test
scripts/make-app.sh && scripts/verify-privacy.sh
```

By contributing you agree that your contribution is licensed under the MIT License.
