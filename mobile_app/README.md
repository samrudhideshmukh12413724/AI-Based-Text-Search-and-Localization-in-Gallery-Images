# DocuLens AI Mobile App (`mobile_app`)

Flutter client (`sdk >=3.2.0 <4.0.0`, package name `ai_image_search`) for **DocuLens AI**.

## Current Architecture (`lib/`)
- `main.dart`: Initializes `ApiService.init()`, generates/loads `X-Guest-Session-ID`, and mounts `AuthScreen`.
- `screens/`:
  - Active flow: `AuthScreen` -> `MainShell` (`DashboardTab`, `SearchTab`, `VaultTab`, `SettingsTab`) + `CameraScanScreen`, `GalleryImportScreen`, `SyncFolderScreen`, `DocumentDetailScreen`.
  - Orphaned legacy screens (`0` callers): `home_screen.dart` (`4,262` lines), `search_screen.dart` (`91` lines).
- `services/api_service.dart`: REST + multipart client communicating with FastAPI (`POST /auth/*`, `POST /upload`, `GET /images`, `POST /search`, `POST /images/sync-check`, `GET /sync/status`).
- `models/search_result.dart`: `VisualObject`, `SearchResult`, `SearchResponse`, `RelatedImage`, `RelationshipResponse`.
- `widgets/`: `BoundingBoxOverlayPainter`, `ConnectionErrorView`, `DocumentCard`, `SearchResultCard`.

## Build, Analyze & Test

Always run `flutter pub get` first (`.dart_tool/package_config.json` is not committed):

```powershell
cd AI_Image_Search/mobile_app
flutter pub get
flutter analyze
flutter test
flutter run
```

## Audited Phase 2A Status (Pending Phase 2B Recovery)
- **Analyzer:** `0 issues` after `flutter pub get`.
- **Tests:** `4 passed, 1 failed` (`test/related_documents_test.dart` passes; `test/widget_test.dart` fails on stale `'AI Document Search'` assertion).
- **Known Open Issues:**
  1. `ApiService.authToken` is not persisted across app restarts; `/auth/me` is never checked.
  2. `CameraScanScreen` reads `res['document']['image_url']` instead of top-level `res['image_url']`, breaking post-scan previews.
  3. `ApiService.findWorkingBaseUrl()` never throws and `ApiService.search()` swallows HTTP/network errors.
  4. `Delete`, `Related Documents`, `Export PDF`, `Tamper Detection`, and `Person Search` backend APIs are not yet wired into active `MainShell` screens.
