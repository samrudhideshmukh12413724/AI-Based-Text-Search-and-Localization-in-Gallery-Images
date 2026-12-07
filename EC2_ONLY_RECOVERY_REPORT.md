# DocuLens EC2-Only Recovery Report

## Status

The Flutter native app now ignores saved/custom non-EC2 backend URLs and probes only `http://98.94.207.213:8000`. This prevents a stale localhost or LAN URL from diverting Android/iOS traffic. Web development keeps its local/custom URL behavior.

The live service is currently responding. No AWS resources, database records, accounts, or authentication configuration were changed by this investigation. A new debug APK including EC2-only routing and the QR payee prompt has been built; it was not installed over USB or on the phone.

## Login request trace

The Login button in `mobile_app/lib/screens/auth_screen.dart` calls `_submitAuth`, which calls `ApiService.login` in `mobile_app/lib/services/api_service.dart`.

`ApiService.login` first calls `findWorkingBaseUrl()`. That function must receive HTTP 200 with JSON containing `"status": "ok"` from `GET /health` before it sends the login request. Therefore:

- If health discovery fails, `POST /auth/login` is not sent.
- The expected login request, only after successful discovery, is `POST http://98.94.207.213:8000/auth/login`.
- Its body is JSON with `username` and `password`; the password is not logged.
- Its timeout is 15 seconds. Health discovery uses a 3-second timeout per candidate.
- On a successful login response, the app parses `access_token` and stores it in Flutter Secure Storage. This step is not reached when health discovery fails.

The FastAPI route at `backend/app/main.py` accepts a `UserLogin` JSON model with `username` and `password`, and returns an access token and user fields. The Flutter request shape matches that model.

## Runtime evidence and root-cause boundary

Previously captured Android logcat showed the app requesting `GET http://98.94.207.213:8000/health` and failing with a `ClientException`. No HTTP status or response body was received. Since health discovery is a prerequisite, those logs indicate that the app did not proceed to `POST /auth/login`; response parsing and JWT storage were not involved.

Fresh host probes in this session attempted `/health`, `/docs`, and `/openapi.json` and received TCP resets before any HTTP response. The user then supplied a read-only EC2 diagnostic excerpt (not independently accessed by this assistant):

- The previously reported instance state, 3/3 AWS status checks, Elastic IP association, and inbound TCP 8000 rule were reported as healthy/allowed, but were not freshly verified here.
- `doculens.service` had started at `06:04:00 UTC`; the status output was collected about 11 seconds later and showed it active, with Uvicorn PID 9862.
- At that time, `ss` showed no listener on port 8000, and `curl http://127.0.0.1:8000/health` failed immediately with `Connection refused`.
- The continued journal shows Uvicorn did not log “Started server process” until `06:04:40`, and did not report “Application startup complete” / bind `0.0.0.0:8000` until `06:04:52`. A later service start completed initialization at `06:05:32`.
- The journal then records an external `POST /auth/login` returning `200 OK` at `06:05:36` and health/image requests returning `200 OK`. This confirms that a client reached the backend and the FastAPI login route succeeded; the log does not prove that the Flutter client parsed or persisted the returned JWT.
- Older journal entries show an upload failing with SQLite `OperationalError: unable to open database file`, and image-processing jobs failing to read image paths. A later manual OpenCV read succeeded for one of those images. These are separate data/upload-processing problems; they do not prove the cause of the health-check failure.

The local source defines `/health` as a simple static response, but FastAPI's startup hook initializes SQLite and warms visual-search and semantic models. The observed failure was a cold-start readiness gap: systemd reported the process as active while Uvicorn was still importing/initializing and no socket was listening. The app probes health once with a 3-second timeout, so a Login press during that window fails before sending `POST /auth/login`. Startup took about 52 seconds from the first systemd start to the first listener; a later restart took about 40 seconds. No evidence identifies which individual import/model initialization caused the delay, and the reason for the intervening systemd stop is not established.

An independent host probe at `06:07:29 UTC` subsequently received `HTTP 200` and `{"status":"ok","service":"AI Document & Image Search","cloud_ready":true}` from the EC2 health endpoint. A GET to `/auth/login` returned `405 Method Not Allowed`, consistent with the route being POST-only. The earlier report that the phone browser returned `OK` and the later service-side 200s are therefore consistent with an intermittent startup/readiness window, rather than a permanently wrong backend URL or invalid login payload.

A fresh external health probe at `06:18:23 UTC` also returned HTTP 200. The app's native default and discovery are now pinned to the EC2 URL, rather than a saved loopback address.

## Changes and verification

Changed in this recovery step:

- `mobile_app/lib/services/api_service.dart`: native URL enforcement, cleanup of saved non-EC2 URLs, and safe test-only URL override.
- `mobile_app/test/auth_connection_recovery_test.dart`: regression test for ignoring saved and newly supplied non-EC2 URLs on native platforms.
- Test setup files: `mobile_app/test/phase2d1_upload_ocr_test.dart`, `phase2d2_semantic_search_test.dart`, `phase2d3_visual_search_test.dart`, `phase2d4_localization_test.dart`, `phase2d6_e2e_integration_test.dart`, `option1_ux_and_actions_test.dart`, `pdf_export_and_config_test.dart`, and `widget_test.dart` explicitly enable the custom URL override for mocked tests.
- `mobile_app/lib/services/upi_payment_info.dart`, `mobile_app/lib/screens/home_screen.dart`, and `mobile_app/lib/screens/document_detail_screen.dart`: read payee/VPA from map-shaped QR metadata and show a recipient review step before opening a UPI app. The payment URI has no amount; the user must verify and approve in their payment app.
- `backend/app/search/exact_search.py`: exact full-phrase matches now require word boundaries; compound OCR fragments remain fuzzy and no longer receive a perfect score automatically.
- Tests: `mobile_app/test/upi_payment_info_test.dart` and the added substring regression in `backend/tests/test_exact_search.py`.

Verification:

- `flutter test test/auth_connection_recovery_test.dart test/pdf_export_and_config_test.dart` — passed, 24 tests.
- `dart analyze lib/services/api_service.dart` — passed, no issues.
- Initial live `/health`, `/docs`, and `/openapi.json` probes — failed before receiving HTTP responses during the unavailable/startup period.
- User-supplied EC2 loopback probe — failed with connection refused while systemd reported the service 11 seconds after start and `ss` showed no listener.
- Later external `/health` probe — passed with HTTP 200 and `status=ok`; external GET `/auth/login` returned expected HTTP 405 for the wrong method.
- User-supplied EC2 journal — records `POST /auth/login` as HTTP 200 after startup. Client-side JWT parsing/storage remains unverified.
- Fresh external health probe at `06:18:23 UTC` — HTTP 200.
- `flutter test test/upi_payment_info_test.dart test/phase2d2_semantic_search_test.dart` — passed, 7 tests.
- `pytest tests/test_exact_search.py tests/test_paper2_and_paper3_enhancements.py -q` — passed, 15 tests.
- Pylance runtime check — substring case scored `0.0`, compound OCR fragment `0.9`, whole-word `Samrudhi` `1.0`.
- `flutter build apk --debug` — passed; output: `mobile_app/build/app/outputs/flutter-apk/app-debug.apk`. The APK has not been installed or tested on a device.
- No test-account credentials were supplied to or used by this assistant. The EC2 journal records a successful login request from an external client, but it does not identify that client or verify its JWT storage.

## Indexing and QR search follow-up

The local source now refreshes document metadata from `GET /images/{id}` while an asynchronously uploaded document is queued/indexing. The detail screen updates OCR text, QR payload, entities, and visual boxes when the backend finishes; it shows an explicit failure/slow status and a manual refresh action instead of leaving the background-indexing placeholder indefinitely. The sync worker now raises `FileNotFoundError` when the saved destination is missing, allowing its existing failure handler to set `indexing_status=failed` rather than incorrectly marking the job completed.

The local backend adds tenant-scoped `POST /search/qr`, which searches decoded QR payload text directly rather than relying on generic multimodal ranking and client-side filtering. The mobile app uses this endpoint when QR & Barcode is selected and refreshes results when entering or leaving that filter. For compatibility with the current EC2 deployment, a 404 from an older backend falls back to general search. Because EC2 was not modified, direct QR-only search is not enabled on the live service until the backend update is deployed.

Follow-up verification:

- `pytest tests/test_sync_worker.py tests/test_qr_recognition_and_search.py -q` — passed, 15 tests, including arbitrary URL QR payload search and guest-tenant isolation.
- `flutter analyze` on the changed detail, search, vault, dashboard, and API service files — passed with no issues.
- `flutter test test/upi_payment_info_test.dart` — passed, 4 tests.
- Latest `flutter build apk --debug` — passed. APK: `mobile_app/build/app/outputs/flutter-apk/app-debug.apk`, 214,124,185 bytes, SHA-256 `4337C9572E91597BAEC736112847F50A286EC972FB01E0BC09FA333E31E659EC`.
- The APK has not been installed on a phone; no USB/ADB device test, live account login, or EC2 deployment was performed. The worker and QR endpoint changes remain local until backend deployment.

## Next required verification

The exact-search fix is source-only and has not been deployed to EC2, so the current cloud search ranking will not include it yet. For phone verification, install the new APK by a non-USB method and confirm sign-in plus QR recipient display; the server log alone cannot prove client-side JWT persistence. The earlier upload journal also contains a SQLite “unable to open database file” failure and asynchronous image-read failures; these remain separate OCR/upload/search issues requiring non-destructive diagnosis.

## Dec 6 user follow-up

At approximately 12:34 IST, a fresh `GET /health` to EC2 returned HTTP 200 with `status=ok`. A safe invalid `POST /auth/register` probe returned HTTP 400 with `Username and password are required`; no account was created, so valid registration on the live service remains unverified. The previously supplied EC2 journal still points to a cold-start readiness gap: systemd reported active before Uvicorn opened its listener, with startup taking roughly 40–52 seconds. The current health response shows the service is reachable now, not that it was continuously reachable during the reported interval.

The registration screen now handles a retry after a signup whose response was lost: if the backend says the username already exists, the app verifies the supplied password with the normal login endpoint. The screenshot's Visual AI state is an empty-results response, not evidence of a network exception; the backend can return zero candidates when no visual regions are indexed or when no candidate passes its score threshold. The image's actual server-side visual-index rows/logs are unavailable here, so the specific cause of this butterfly miss is unconfirmed. The empty state now tells the user to confirm indexing and retry. Existing category storage is not yet populated or exposed as category grouping in the app.

Latest mobile validation: `flutter analyze` passed; `flutter test test/auth_registration_retry_test.dart test/auth_connection_recovery_test.dart` passed (21 tests); and `flutter build apk --debug` passed. Latest APK is 214,125,123 bytes with SHA-256 `AF955DFEDA3148A419896E5B77EED05D7F01D8741B6DC9E0BDBD488C3DDD306A`. The APK was not installed on-device. No EC2 changes, valid live registration attempt, or device logcat capture was performed.
