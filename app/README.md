# XCOMIX Flutter Anime Module (`lib/anime/`)

The Anime section in `app/lib/anime/` runs **100% on-device** using public discovery metadata (AniList, Jikan, AniZip) and Aniyomi-compatible extension sources — with zero backend servers or API keys required.

## Files Included

- `anime_extensions.dart` — Aniyomi `index.min.json` repository manager (pre-configured with `https://raw.githubusercontent.com/yuzono/anime-repo/repo/index.min.json`), custom repo support, and source enable/priority persistence.
- `anime_source.dart` — Aniyomi data models (`SAnime`, `SEpisode`, `AnimeVideo`, `AnimeSubtitle`, `AnimeSkipSegment`) and season-aware title matching utilities.
- `anime_sources.dart` — Pure-Dart implementations of `AniKoto`, `KickAssAnime`, `AniZone`, `AnimeSalt`, and `AnimeHeaven` (including AES-256-CBC + HMAC-SHA256 MegaPlay decryption).
- `anime_local_proxy.dart` — Local loopback HTTP proxy (`127.0.0.1`) for same-origin HLS/MP4 playback, header injection, HTTP Range seeking, and SRT/ASS-to-WebVTT subtitle conversion.
- `anime_extensions_screen.dart` — Extension repository manager and source catalog browser (`Popular`, `Latest`, `Search`).
- `anime_api.dart` — Unified AniList/Jikan/AniZip metadata fetcher + multi-source episode & stream resolver with preloading.
- `anime_models.dart` — Anime, episode, stream, subtitle, skip-segment, and schedule models.
- `anime_library.dart` — Watchlist & watch history persistence.
- `anime_widgets.dart` — Shared anime cards, shimmers, episode pagination/search controls, and status sheets.
- `anime_detail.dart` — Anime info, cast, trailer, paginated/searchable episode list, and extension switcher.
- `anime_player.dart` — Same-origin HTML5/HLS player with WebVTT subtitles, server/source switching, speed/fit/quality controls, Skip Intro/Outro, and auto-next episode preloading.
- `anime_screens.dart` — Anime Home, Browse, Search, and Library tabs.
