# CloudPool

CloudPool is a lightweight Flutter Android app for connecting cloud accounts, managing files in one place, moving files between providers, and making better use of each account's storage. Each provider keeps its own quota; CloudPool shows combined visibility without treating storage as one shared pool.

## Product scope

- **Foundation:** CloudPool registration/login, multiple provider accounts, account management, and per-account storage usage.
- **Storage dashboard:** combined usage, per-account quotas, recent transfer state, and low-space indicators.
- **Unified file manager:** browse/search by connected account, sort by name/date/size, filter by type, upload/download, preview supported image/text files, and show provider/location.
- **Cross-cloud transfers:** select one or more files in Files, choose a destination, verify copies, and review/retry transfer history. Transfers preserve source files; users can delete them separately from the file manager.
- **Storage allocation:** basic available-space rules, destination recommendation, and manual selection in transfers.
- **Optional phone backup:** photo/video and album selection, Wi-Fi controls, duplicate avoidance, progress, and history.
- **Optional Gmail Storage Rescue:** Gmail is authorized separately; review large attachments, copy selected items to Drive, verify copies, and decide manually whether to delete original messages.
- **Optional CloudPool sync:** account login can sync account metadata, settings, and transfer history; provider credentials remain protected in device secure storage and must be reauthorized on a new device.

Initial provider priorities are Google Drive first, JioCloud when supported API access is confirmed, then other integrations. OneDrive and Dropbox adapters are present. iCloud is out of initial scope until a supported integration is confirmed.

## Android smoke test

The app can launch without Supabase, but real cloud operations require provider OAuth configuration.

1. Install Flutter and Android Studio. Connect an Android phone with USB debugging enabled, or start an emulator.
2. Run:

   ```powershell
   flutter pub get
   flutter devices
   flutter run -d <device-id> --dart-define=GOOGLE_SERVER_CLIENT_ID=<web-oauth-client-id>
   ```

If `flutter devices` lists the phone as unauthorized, unlock it and accept the **Allow USB debugging** prompt, then run `flutter devices` again.

On Windows, if `flutter pub get` reports that plugins require symlink support, enable **Developer Mode** in **Settings → System → For developers**, then rerun `flutter pub get`.

## Supabase setup

1. Create a Supabase project. In **Project Settings → API** (or **API Keys**), copy the **Project URL** and public **anon/publishable** key. Do not use the `service_role` key in the app.
2. In Supabase **SQL Editor**, run `202612180001_cloudpool_core.sql`, `202612180002_device_keys.sql`, `202612180003_provider_token_vault.sql`, and `202612180004_remove_deferred_features.sql` in order.
3. Deploy the token storage Edge Function and set its encryption key as a server secret:

   ```powershell
   supabase functions deploy provider-token-vault --verify-jwt
   supabase secrets set TOKEN_ENCRYPTION_KEY=<base64-encoded-32-byte-key>
   ```

4. Supply only the public app values at launch:

   ```powershell
   flutter run -d <device-id> `
     --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co `
     --dart-define=SUPABASE_ANON_KEY=<public-anon-or-publishable-key> `
     --dart-define=GOOGLE_SERVER_CLIENT_ID=<web-oauth-client-id>
   ```

For local Windows development, you can keep these values in an ignored `supabase.env.json` and launch using `Set-ExecutionPolicy -Scope Process Bypass -Force; .\tool\run_android.ps1 -DeviceId <device-id>`. The script maps `SUPABASE_PUBLISHABLE_KEY` (or `SUPABASE_ANON_KEY`) to the app define. Add `GOOGLE_SERVER_CLIENT_ID` with the Web application client ID; it is passed as the Android `serverClientId`. The Android OAuth client remains identified by the app package and signing certificate in Google Cloud Console.

The app reads Supabase values in `lib/services/identity_service.dart`. Never put the service-role key, provider client secrets, or token encryption key in Flutter or source control.

## Provider OAuth setup

- **Google Drive:** The Android OAuth client uses package `com.example.cloudpool` and the Android signing certificate fingerprint. Pass the Google **Web application** OAuth client as `GOOGLE_SERVER_CLIENT_ID` for Android `serverClientId`. Gmail authorization is a separate, optional user action and is not requested for Drive-only use.
- **OneDrive:** Register a Microsoft public/mobile client, enable the delegated file scopes used by the app, and pass `CLOUDPOOL_ONEDRIVE_CLIENT_ID`.
- **Dropbox:** Register an OAuth app with redirect URI `com.example.cloudpool:/oauthredirect`, enable the required file scopes, and pass `CLOUDPOOL_DROPBOX_CLIENT_ID`.
- **JioCloud/iCloud:** Do not enable until API access, supported authentication, permissions, and terms are verified.

## Deliberately out of scope

CloudPool no longer includes the AI chatbot, AI recommendations, distributed storage vault/snapshots, device trust and remote logout, security-history screens, complex storage reports, social features, document editing, enterprise administration, or extra automation/animation systems. Basic storage rules and transfer/backup status are enough for the product's initial purpose.

## Current limits to address

- Provider integrations need real OAuth app setup and account testing. Google Drive requests now use the selected account's account-bound authorization and validate the account during reauthorization; after an app restart, Google may ask the user to select that account again. Verify this flow with two Google test accounts on Android. JioCloud integration waits on API access verification.
- File previews currently support images and text files only. Video/audio previews and provider-wide search filters still need work.
- Search walks at most 500 folders per connected account. The dashboard now shows recently previewed/downloaded files.
- Gmail scans up to 100 matching messages per request and copies attachments individually.
- Transfers resume between files, not at byte offsets. Large-file streaming and resumable chunk uploads are not implemented.
- Supabase sync covers account metadata, migration history, backup history, and settings; provider tokens remain on the device, so users reconnect providers on a new device.
- Push notifications are not implemented. In-app transfer status and basic low-space warnings are the intended initial alerts.
