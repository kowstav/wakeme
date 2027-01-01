# Wake Me for iPhone and Mac

Two apps from one project: `WakeMe` (iOS 26, with a widget and three Focus extensions) and
`WakeMeMac` (macOS 26). They share the screens in `WakeMe/` and the logic in `WakeMeCore/`.
`WakeMe/iOS` and `WakeMeMac` hold what only one of them does. How the Mac differs, and why:
[ADR 0023](../../docs/adr/0023-mac-companion.md).

## Run

You need Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Node 24.

```bash
npm ci && npm run dev -w @wakeme/api
```

```bash
cd apps/ios && xcodegen generate && open WakeMe.xcodeproj
```

Debug builds talk to that local backend at `http://127.0.0.1:8787` and offer a development sign-in.
`WakeMe.xcodeproj`, the `Info.plist` files and most entitlements are generated: change
`project.yml`, not them. A Debug Mac app is signed for this machine only, so it can't use the
shared keychain: it asks you to sign in again after each launch.

## Test

```bash
cd apps/ios/WakeMeCore && WAKEME_DEV_BACKEND=http://127.0.0.1:8787 swift test
```

```bash
cd apps/ios && xcodebuild -project WakeMe.xcodeproj -scheme WakeMeMac -destination 'platform=macOS' test
```

```bash
cd apps/ios && xcodebuild -project WakeMe.xcodeproj -scheme WakeMe -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO test
```

The Mac screen tests need the local backend and are skipped without it. They open real windows, keep
screenshots in the test result and ring at zero volume. Simulator results say nothing about real
alarms: AlarmKit, audio routes and the Lock Screen need a physical iPhone.

## Release

1. Join the Apple Developer Program and register `app.wakeme.ios` for iOS and macOS, plus its
   `.widget`, `.focus-monitor`, `.shield-config` and `.shield-action` extensions and the app group
   `group.app.wakeme.ios`. Ask Apple for Family Controls distribution on the iPhone app and the
   three Focus extensions: the iPhone app can't be signed for the App Store until it is granted.
2. Create `Config/Secrets.xcconfig` (never committed). These are public client values, not secrets
   of the server. In an xcconfig `//` starts a comment, hence `$()`:

   ```
   WAKEME_API_BASE_URL = https:/$()/api.example.com
   WAKEME_SUPABASE_URL = https:/$()/project.supabase.co
   WAKEME_SUPABASE_ANON_KEY = sb_publishable_...
   WAKEME_REVENUECAT_IOS_KEY = appl_...
   ```

3. Commit, then build a signed package to check:

   ```bash
   DEVELOPMENT_TEAM=ABCDE12345 apps/ios/tools/release.sh iphone
   ```

   ```bash
   DEVELOPMENT_TEAM=ABCDE12345 apps/ios/tools/release.sh mac
   ```

   Adding `--upload` sends the build to App Store Connect.

A Release build stops with an explanation if an address is missing or not HTTPS, or if a secret key
was put where the public one belongs (`tools/check-release-config.sh`).

The store answers, permissions and review notes are in
[docs/store/app-store.md](../../docs/store/app-store.md).

## Pictures and strings

- App icons: `swift tools/make-app-icons.swift AppIcon` draws both sets, in the colours of Android's
  launcher icon.
- Colours, icons and fonts: `packages/design-tokens/generate.ts`.
- Notification words: `WakeMe/en.lproj/Localizable.strings`. The server sends keys;
  `services/api/test/push-copy.test.ts` fails if a key is missing or the words drift.
