# Omvera v1.10.2 — source

Omvera Android app (formerly XCOMIX), version **1.10.2+57**, package `top.xcomix.app`.
Tagline: Every story. One app.
Media sections: Anime, Movies, Drama, Manga, Novels.

## Structure
- Flutter app under `app/` (`app/lib`, `app/android`, `app/test`)
- Web assets under `public/` where present
- GitHub workflow under `.github/`

## Build
Flutter 3.24.5:
```bash
cd app
flutter pub get
flutter build apk --release --split-per-abi
```

## Notes
- Signing keystore and `key.properties` are intentionally NOT in this repository.
  Signed release builds need the owner's own keystore + `app/android/key.properties`.
- Binary image assets are not included in this upload; add them from the original
  project if a build needs them.
- Public release at upload time was v1.9.4; v1.10.2 was a test build.
