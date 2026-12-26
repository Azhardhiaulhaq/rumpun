# Rumpun Flutter prototype

## 0.6.0+10 (2026-12-26)

- Anggaran: one monthly cap split into pots that can cover several categories, with alerts at 90% and 100%.
- Evaluasi mingguan: what went well, what went wrong, and what to watch, exported as PDF or CSV.
- Stok rumah: household goods with quantities, low-stock marks, and one tap to the shopping list.
- Pindai struk belanja: a photo of any store's receipt fills Dapur and Stok after a review.
- Beranda puts money, pending reviews, and shopping first, and Keuangan shows all six views without scrolling sideways.
- Tapping a notification opens the screen it is about, also when the app was closed.

## 0.5.1+9 (2026-12-03)

- Pay a debt straight from an account: `Bayar utang` on the account sheet, a debt target in `Catat` → `Pindah`, and `Bayar utang` in the `⋯` menu. The account balance and the remaining debt drop together, with a preview of what is left.
- Confirm a Tinjau `Pindah` candidate into a debt. `Keluar` and `Pindah` only offer debts you owe and `Masuk` only offers receivables; the backend rejects a mismatched direction.
- One-tap and group confirm in Tinjau honour a learned debt.
- Reversing a debt payment in Riwayat reopens the debt instead of leaving it paid down.

## 0.5.0+8 (2026-12-02)

- Tap any transaction in Riwayat to edit description, amount, date, account, or category in place, link it directly to an active debt, or reverse it.
- Add month switcher, live Masuk/Keluar/Selisih summary strip, cursor pagination, and CSV export/share in Riwayat.
- Add per-user favorite account pinning (`Favorit` group + prioritized quick chips in `Catat`) and account owner filter pills (`Azhar`, `Lita`, `Bersama`).
- Add Tinjau auto-learning rules (`Aturan otomatis`) that remember merchant, recipient, and bank choices, plus 1-tap confirm directly as a debt payment.
- Add monthly recurring bills (`Tagihan rutin` inside the Utang tab + Ringkasan upcoming bills card) with 1-tap pay, undo, debt-linked cicilan, and push due reminders.
- Add Ringkasan month switcher, monthly cashflow & savings-rate snapshot, and interactive category donut drill-down into filtered Riwayat.
- Add receipt and transfer screenshot auto-fill (`Scan`) inside `Catat` using vision extraction without storing raw images.

## 0.4.0+7 (2026-12-01)

- Revamp Keuangan with a unified quick-record sheet (`Keluar`, `Masuk`, `Pindah`, plus `Lainnya`), Rp amount shortcuts, horizontal account chips, and inline category creation.
- Add Utang & Piutang tracking (`Utang` tab) with progress bars, payment history, and linked or manual repayments, plus net-worth after debt on Ringkasan.
- Group Tinjau candidates by source account or issuer with collapsible sections, 1-tap group confirmation, multi-select bulk actions (confirm, edit, reject, duplicate), and a 1-sheet edit and confirm flow.
- Add Riwayat filters by account, category, transaction type, and search query, grouped by date.
- Upgrade Akun & aset with an account detail sheet (recent transactions, jump to filtered Riwayat, rename, and delete or archive with restore).
- Add full category management (add, edit name and monthly budget, and delete with transaction reassignment) for Pengeluaran and Pemasukan.

## 0.3.0+6 (2026-10-30)

- Edit account balances with balanced correction transactions and preserved history.
- Track household ingredients in Dapur, including quantities, storage locations, stored dates, and optional use-by dates.
- Automatically add checked purchases to Dapur; undo the transfer by unchecking. Existing bought items are backfilled.
- Request cooking ideas from pantry contents with servings and preferences, then remove ingredients used up.
- Refine Daftar with cookbook typography, side-by-side navigation, and full-width Dapur actions.


A phone-first Flutter client for the initial Rumpun flow:

- splash that resumes a stored session
- Google sign-in, the only way into the app
- onboarding: create a household, or accept an invitation waiting for your email
- the ledger: real balances, recording money, and moving it between accounts
- the review inbox for proposed transactions from Gmail or forwarded email
- member roster with email invitations and withdrawal
- home with balance privacy control and transaction actions
- transaction review with editable confirmation and rejection
- explicit ready, loading, empty, and error states on data screens

Authentication and membership are real: `/auth/google`, `/auth/refresh`, `/auth/logout`, `/onboarding/*`, and `/household/*` are called over HTTP, and the refresh token is kept in the platform keychain. There is no email or password form; Google carries the identity. The home and review screens still show demo financial figures, which are marked as such on screen.

## Configure

Copy `.env.example` to `.env` and fill it in. The file is gitignored.

```sh
cd src/frontend
cp .env.example .env
```

| Key | Notes |
| --- | --- |
| `RUMPUN_GOOGLE_CLIENT_ID` | The **Web** client ID from Google Cloud Console. The backend verifies the ID token's `aud` against it, so the Android and iOS client IDs do not work here. |
| `RUMPUN_API_BASE_URL` | Where the app looks for the API, including the `/api/v1` prefix. `http://10.0.2.2:8000/api/v1` reaches the host from an Android emulator; a physical phone needs a LAN address or a tunnel. |

Recording money requires an `Idempotency-Key`, generated once per sheet rather than per attempt, so a retry on a weak connection cannot post the same amount twice.

The one-tap Gmail connection lives under Profil, then Hubungkan Gmail.
The backend setup and Google verification requirements are in `docs/gmail-connect-setup.md`.
The older forwarding endpoint is documented in `docs/email-forwarding-setup.md`.

Signing in does not create a household. A first-time user lands on onboarding and either starts one or accepts an invitation sent to their email, so an invited family member joins the existing ledger instead of an empty one of their own.

## Akun, Belanja, and Dapur

Under Keuangan → Akun & aset, tap a cash/bank/wallet account and choose its actual balance. The difference is recorded as a balanced Koreksi transaction, not an overwrite of past transactions. Loans and credit cards ask for the amount owed. Investments and physical assets retain their separate valuation history.

Daftar has a side-by-side Belanja & catatan / Dapur selector. Checking any checklist purchase automatically adds it to Dapur with its quantity, note, and purchase date, initially in Kulkas. Change its storage to Freezer or Rak in Dapur when needed. The checked shopping row remains visible; unchecking removes its linked pantry entry. Clearing or deleting the shopping row does not remove stored ingredients. Repeating a checked request never duplicates an ingredient or recreates one already consumed. Existing checked purchases are backfilled on deployment. Dapur also supports manual entry, stored dates, optional use-by dates, editing, and removal when used up.

Cari ide masak sends the stored ingredients, quantities, storage dates, and optional preferences to the backend's configured recipe provider. The provider key stays on the server. Suggestions are generated only on request, shared with the household, and remain available until another request succeeds. Sudah dimasak lets you select which ingredients were completely used up; it does not subtract partial quantities automatically. Recipe-provider configuration is documented in the backend README.

`RUMPUN_GOOGLE_CLIENT_ID` is not optional. Google sign-in is the only entry point, so a build without it shows an explanatory message where the button would be, rather than a dead control.

These are **compile-time** values. Editing `.env` has no effect until the next build; hot reload will not pick it up.

## Run against a local backend

Start the API first:

```sh
cd src/backend
docker compose up -d
```

Then run the app:

```sh
cd src/frontend
flutter run --dart-define-from-file=.env
```

The same flag works for `flutter build` and `flutter test`. If `.env` is missing, Flutter stops with `Did not find the file passed to "--dart-define-from-file"` rather than building an app that cannot sign in.

A single value can still be overridden on the command line, which wins over the file:

```sh
flutter run --dart-define-from-file=.env \
  --dart-define=RUMPUN_API_BASE_URL=http://192.168.1.10:8000/api/v1
```

VS Code users get this automatically: `.vscode/launch.json` passes the flag for both run and profile configurations.

Google sign-in additionally needs the running build's signing certificate registered in Google Cloud Console. For a debug build that is the debug keystore SHA-1:

```sh
keytool -list -v -keystore ~/.android/debug.keystore \
  -alias androiddebugkey -storepass android -keypass android
```

Each machine has its own debug keystore, so every developer adds their own SHA-1 to the same Android OAuth client. A missing fingerprint surfaces as `ApiException: 10` with no further detail.

## Prototype controls

On the home and review screens, the three-dot menu switches between data, loading, empty, and error states. This is only a review aid for the screens that are not yet backed by the API.

## Checks

```sh
cd src/frontend
flutter analyze
flutter test
```

`test/` runs offline against a mocked HTTP client and needs no configuration. The contract tests in `test_live/` talk to a real backend and are excluded from the default run:

```sh
cd src/backend && docker compose up -d
cd ../frontend && flutter test test_live --tags live
```

Point them at a tunnel to check what a phone will actually reach:

```sh
flutter test test_live --tags live --dart-define-from-file=.env
```

## Kitchen delivery checks (2026-10-30)

- Backend: 161 tests passed; Ruff and mypy passed. Frontend: 116 tests passed, analyzer clean, release APK built and installed on Samsung SM-S711B without clearing app data.
- Production: migration `a4c8e2f61d57` applied after backup `/home/azhar/rumpun/backups/before-pantry-202610301058.dump` (31 table-data entries verified). API health passed; pantry routes require authentication. Recipe credentials live only in the server's ignored deployment environment.
- Samsung: opened Akun correction sheet without saving; opened the real shopping list and stock/storage selector without moving real purchases; added, edited, and removed `Telur test Rumpun`. Confirmed pantry counts returned to zero and empty-state recipe action disabled.
- Recipe provider: a real `cc/claude-opus-5-5` call produced three validated Indonesian recipes in 23.5 seconds. Later Samsung requests reached production but 9router returned 503 wrapping Claude's 429 rate limit. The app displayed its retryable error; successful recipe generation on Samsung was not observed.
- Antislop: cookbook direction recorded in `DESIGN.md`; narrow list (320px) and pantry/recipe (360px, 1.6× text) checks passed. Metadata contrast on the neutral ingredient surface is 6.61:1; white primary-action text on clay is 5.80:1. Existing Material controls and focus handling remain. Full keyboard-only and every-control physical-device acceptance were not performed.

### Feedback revision: automatic purchases and compact navigation

- Production migration `c2e7f9a31b64` backfilled the existing checked purchase without changing its date. Backup: `/home/azhar/rumpun/backups/before-auto-pantry-202610301136.dump` (33 table-data entries verified).
- Backend full suite: 167 tests passed; focused pantry/list suite: 28 passed; Ruff and mypy clean. Frontend full suite: 117 passed. Analyzer clean; after the Dapur button revision, all seven pantry scenarios passed again and the release APK was rebuilt and installed.
- Samsung smoke: side-by-side navigation and full-width clay cooking action / forest-outline add action observed. Created `Telur test otomatis, 2 butir`, checked it, followed Lihat, and observed it in Dapur alongside the backfilled purchase. Unchecked it, confirmed automatic removal from Dapur, then deleted the temporary shopping row. Real purchases and balances were not edited.
- Antislop revision gate: direction and hierarchy recorded in `DESIGN.md`; selected-tab contrast 8.68:1, primary-label contrast 5.80:1. 320px/1.6× navigation test checks both tabs stay on one row and switch views; 360px/1.6× pantry scenarios pass. No new assets, decorative effects, or dead actions added.
