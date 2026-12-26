# Rumpun backend

FastAPI modular monolith for Rumpun's first backend slice. PostgreSQL is the production system of record; SQLite is used only by the deterministic test suite.

## Features

- Email/password registration and login with Argon2id password hashes
- Google ID-token sign-in behind an injectable verifier
- Signed short-lived access tokens and hashed, rotating, revocable refresh sessions
- Household tenant context and membership-scoped reads
- Posting-derived dashboard balances
- Candidate inbox, detail, optimistic edits, review state transitions, and idempotent confirmation
- Balanced double-entry postings, database-backed idempotency, audit events, and structured metadata-only request logging
- SQLAlchemy 2.x models and an Alembic initial migration

## Local setup

Python 3.12 and PostgreSQL 16 or newer are expected.

```bash
cp .env.example .env
# Replace RUMPUN_JWT_SECRET and adjust the database URL.
python -m venv .venv
. .venv/bin/activate
pip install -e '.[dev]'
alembic upgrade head
uvicorn app.main:app --reload --no-access-log
```

OpenAPI UI is at `http://localhost:8000/api/v1/docs`. The schema is at `/api/v1/openapi.json`.

Docker Compose provides PostgreSQL, the API, and the Gmail and push workers:

```bash
cp .env.example .env
docker compose up --build
```

If another local service already holds port 8000, pick a different one:

```sh
RUMPUN_API_PORT=8010 docker compose up --build
```

The compose credentials are local development placeholders and must not be used for deployment.

## Validation

```bash
ruff format --check .
ruff check .
mypy app
pytest
```

Check migrations against a throwaway PostgreSQL, because older ones add constraints that SQLite cannot:

```bash
docker run -d --rm --name rumpun-migcheck -e POSTGRES_PASSWORD=x -p 55432:5432 postgres:16-alpine
export RUMPUN_DATABASE_URL=postgresql+psycopg://postgres:x@localhost:55432/postgres
alembic upgrade head && alembic check
```

## API endpoints

All application endpoints use `/api/v1`.

- `GET /health`
- `POST /auth/register`
- `POST /auth/login`
- `POST /auth/google`
- `GET /onboarding/invites`
- `POST /onboarding/household`
- `POST /onboarding/invites/{id}/accept`
- `POST /onboarding/invites/{id}/decline`
- `GET /accounts`
- `POST /accounts`
- `GET /transactions`
- `POST /transactions`
- `POST /transfers`
- `GET /inbox/address`
- `POST /inbox/address`
- `POST /inbox/address/rotate`
- `POST /inbound/email`
- `GET /household`
- `PATCH /household`
- `GET /household/people`
- `POST /household/invites`
- `DELETE /household/invites/{id}`
- `POST /auth/refresh`
- `POST /auth/logout`
- `GET /dashboard`
- `GET /candidates`
- `GET /candidates/{candidate_id}`
- `PATCH /candidates/{candidate_id}`
- `POST /candidates/{candidate_id}/confirm`
- `POST /candidates/{candidate_id}/reject`
- `POST /candidates/{candidate_id}/duplicate`
- `GET /gmail/connection`
- `POST /gmail/connect`
- `GET /gmail/oauth/callback`
- `DELETE /gmail/connection`
- `POST /gmail/sync`
- `GET /gmail/sync/{job_id}`
- `POST /notifications/devices`
- `GET|POST /lists`, `GET|PATCH|DELETE /lists/{id}`
- `POST /lists/{id}/items`, `PATCH|DELETE /lists/{id}/items/{item_id}`, `POST /lists/{id}/clear-checked`
- `GET|PATCH /lists/preferences`
- `GET|POST /pantry`, `PATCH|DELETE /pantry/{id}`, `POST /pantry/consume`
- `POST /pantry/ideas`, `GET /pantry/ideas/latest`
- `GET|POST /stock`, `PATCH|DELETE /stock/{id}`, `POST /stock/{id}/adjust`
- `POST /stock/to-list`, `POST /stock/from-pantry`
- `POST /receipts/parse`, `POST /receipts/groceries/parse`, `POST /receipts/groceries`
- `DELETE /notifications/devices`
- `GET|PUT /budget`, `GET /budget/weeks/{day}`

Authenticated routes accept `Authorization: Bearer <access-token>`. `X-Household-ID` selects an active household, and membership is verified in the same query. If omitted, the earliest membership is selected. Confirmation requires `Idempotency-Key`.

## Security and operational limits

## Recording money

Every transaction is double entry: two postings that sum to zero.
An expense moves value out of an account and into household equity; income does the reverse; a transfer moves it between two accounts and leaves the total untouched.
Balances are therefore always derivable from the postings, and no screen has to trust a stored total.

Amounts are unsigned integers in the currency's smallest unit, and `transaction_type` carries the direction.
A signed amount plus a type would let a client negate the value twice, so the API returns the magnitude everywhere.

`POST /transactions` and `POST /transfers` require an `Idempotency-Key`.
A phone on a weak connection retries, and a retry must not post the money a second time.
The same key with a different body is a `409`: replaying the first result would silently swallow the second payment.

Owners, admins, and members can record money.
Viewers and children can read the ledger but never write to it.

## Household budget

A household has one plan: a monthly cap in its base currency, split into pots.
A pot covers one or more spending categories, and a category belongs to at most one pot.
Exactly one pot is the catch-all.
It takes every category no other pot claims, plus spending without a category, so the pots always add up to everything the household spent.
Pots may add up to less than the cap but never more.

Spending means posted expenses minus refunds, in the household's own calendar, from household-visible accounts in the base currency.
Reversed entries do not count.
Restricted accounts are left out for everyone, so two members never see different totals for the same budget.
Spending in other currencies is reported beside the weekly review rather than converted, because no exchange rate is recorded.

Each pot has a kind that decides how the weekly review judges it:

- `daily`: spent bit by bit and held to a weekly share.
- `monthly`: a bill that lands once, held only to its monthly limit.
- `goal`: money the household wants to give or set aside, where reaching the amount is good and spending less is never praised.

`PUT /budget` replaces the whole plan and carries the `version` the editor started from.
A stale version answers `409 budget_changed`, so two people editing at once cannot silently overwrite each other.
Pots keep their id when it is sent back.

`GET /budget/weeks/{day}` reviews the Monday to Sunday week containing `day`: what went well, what went wrong, and what to watch.
A weekly share spreads each month's limit evenly over its days, so a week across two months is split between them.
Every finding is computed from the ledger; no language model is involved.
Past weeks are measured against the current plan, because earlier versions of the plan are not kept.

The push worker compares the ledger with the plan on every cycle, and announces 90% and 100% of each pot and of the monthly cap once per month.
It checks the ledger itself rather than being called by the endpoints that record money, so edits, recategorised transactions, and lowered limits are all noticed.
Everything that crossed a limit since the last cycle is folded into one push per person.
Raising a limit and reaching the new one is announced again.
On Monday from 08:00 household time it also invites everyone to last week's review.

The older `budget_atomic` on a category is still accepted for app versions up to 0.5.1, but nothing reads it and it no longer triggers a push.

## Pantry and cooking ideas

The pantry (Dapur in the app) records what the household has stored, where (`fridge`, `freezer`, `shelf`), and since when.
Checking a food item with `PATCH /lists/{id}/items/{item_id}` automatically adds it to the pantry, in the fridge, with today's UTC date, its quantity and note, and the member who checked it. The checked row stays in the checklist. Its pantry client id is `list-item-<item id>`.
Unchecking removes the linked pantry item. Retrying an already-checked update does not add another item, including after that purchase has been consumed or deleted from the pantry. Uncheck and check again to record a new purchase.
Clearing checked rows, deleting a row, or deleting a checklist leaves its pantry purchases intact. If the pantry has reached its 500-item limit, checking fails without saving any part of that item update.
Migration `c2e7f9a31b64` backfills existing checked checklist rows that have no linked pantry item, using the checked date (or creation date when absent), quantity, note, and checker. It does not remove checklist rows or overwrite inventory; its downgrade keeps the backfilled purchases.
Viewers and children can read the pantry but not change it.

`POST /pantry/ideas` asks a language model for three recipes that use the oldest items first and stores the answer so every member sees it through `GET /pantry/ideas/latest`.
A household can ask twelve times per UTC day.
The model is reached through any OpenAI-compatible chat completions API:

- `RUMPUN_RECIPE_API_URL`: base URL ending in `/v1`. When unset, the endpoint answers `503 recipe_service_unavailable`.
- `RUMPUN_RECIPE_API_KEY`: sent as a bearer token.
- `RUMPUN_RECIPE_MODEL`: defaults to `cc/claude-opus-5-5`.
- `RUMPUN_RECIPE_TIMEOUT_SECONDS`: defaults to `90`.

A failed call or a reply that is not the expected JSON answers `502 recipe_service_failed` and stores nothing.

## Household stock

The stock (Stok in the app) counts non-food household goods: soap, tissue, detergent, medicine.
Each item has a name, a `group` (`bath`, `clean`, `kitchen`, `health`, `other`), a `quantity` with a `unit`, a `min_quantity`, and an optional note.
`status` is `out` at zero, `low` at or below `min_quantity`, and `ok` otherwise; `GET /stock` lists them in that order.
Without a `min_quantity`, an item bought in multiples warns at the last one, and an item kept singly only warns when it is used up.
Quantities are stored as whole thousandths, so `0.5` is exact, and they never go below zero.
A household can track 500 items, with one row per product name; `Shampoo` and `sampo` count as the same name, and a second add answers `409 stock_name_taken`.
Viewers and children can read the stock but not change it.

`POST /stock/{id}/adjust` takes `{"client_id", "delta"}` and applies the delta to the current quantity while holding the row lock, so taps from two phones all count.
The same `client_id` is applied once: a retry returns the current item, and reusing it for another delta or item answers `409 stock_adjust_reused`.
`PATCH /stock/{id}` can also replace `quantity` after a recount, but only together with the `expected_quantity` it replaces; if someone changed it meanwhile the answer is `409 stock_conflict` with the current number.
`POST /stock/to-list` puts goods on a shopping list: every low or used-up item, or exactly the given `item_ids`.
It uses `list_id`, or else the most recently changed checklist, or else a new one named Belanja rumah, and it skips items already waiting on any open list.
Each item reports that list as `on_list`.
`POST /stock/from-pantry` moves a household good that ended up in the pantry into the stock in one step.

### Where a checked item goes

Checking a list item sends household goods to the stock and everything else to the pantry, and the item reports which as `stored_in` (`stock` or `pantry`).
An item is a household good when it was added from the stock (`stock_item_id`), when its name matches something already in the stock, or when `app/stock.py` recognises it as one.
The decision is made on the server, so app versions that only send `checked` are routed correctly too.
A purchase adds to the matching item: the same name, or the only item that differs just in pack size.
Several possible matches are never guessed between; a new item is made instead.
A number in the item's quantity is added in the stock's unit, and a pack size such as `750 ml` counts as one package.
Unchecking takes back exactly what that check added, never below zero, and removes the item only if the purchase created it and nobody has used, bought, or edited it since.
Retrying a check or an uncheck changes nothing, and the pantry guarantees above hold for the stock as well.
Migration `f4b7d2c86e31` creates the stock and receipt tables and marks already checked rows as `stored_in` `pantry`; it does not move existing pantry items.
Its downgrade drops the stock and saved receipts and keeps lists and pantry.

## Grocery receipts

`POST /receipts/groceries/parse` reads one receipt from one to five photos (`photos: [{"image_base64", "mime_type"}]`, JPEG, PNG, or WebP, top to bottom) and returns lines for a person to review.
It uses the same language model settings as cooking ideas, and the model must accept images.
Nothing is stored, neither the photos nor the lines.
Photos and the names of up to 200 stock items are sent to the model, so it can recognise goods the household already tracks.

The answer has `store`, `purchased_on`, `total_atomic` in rupiah, and up to 150 `items` with the printed text (`raw`), readable `name`, `quantity`, `unit`, line `price_atomic`, `destination` (`fridge`, `freezer`, `shelf`, `stock`, `skip`), stock `group`, `confidence`, and the stock item it would restock (`match`).
Anything unreadable is `null` and listed in the line's `unsure`; discounts, taxes, fees, and bags are `skip`.
`total_status` compares the line prices with the total: `match`, `mismatch`, `missing_total`, or `missing_prices`.
`incomplete` is true when lines were cut off or could not be understood, and `already_saved` names an earlier saved receipt with the same date and total.
The reply is treated as untrusted: every field is checked, unknown values are dropped, and text on the receipt is never followed as an instruction.

Failures are `503 receipt_parser_unavailable` without configuration, `422 receipt_photo_invalid`, `413 receipt_photos_too_large`, `422 receipt_unreadable`, `422 receipt_no_items`, `504 receipt_timeout`, and `502 receipt_parse_failed`.
A household can scan thirty receipts per hour; like the other limits it is process-local.

`POST /receipts/groceries` saves the reviewed lines, food to the pantry and goods to the stock, in one transaction: all of them or none.
Its `client_id` makes a double tap or retry return the first result, and the same id with different lines answers `409 receipt_already_saved` without changing anything.
A `stock` line needs a quantity; with `stock_item_id` it is added to that item in that item's unit, otherwise by name as a purchase from a list would be.
Saving a receipt never records money; the app offers the total to the ordinary transaction form instead.

## Transaction email

Rumpun supports a separate one-tap Gmail grant for each signed-in user and household.
The automatic Gmail sync discovers new message IDs every 30 minutes, and Jev classifies message content when its API key is configured.
The worker also processes user-requested lookback syncs about every 30 seconds, skipping email IDs that it has already seen.
Likely transactions become candidates that a person must confirm before they reach the ledger.
See `docs/gmail-connect-setup.md` for OAuth, encryption, scheduling, and Google verification requirements.
The push worker sends new review, bill, and budget alerts through FCM.
See `docs/firebase-android-deployment.md` for its credentials, role, and Android setup.

The older forwarding endpoint remains available for existing setups.

With forwarding, each household gets an unguessable address and forwards only the mail it wants Rumpun to see.

The address is a secret in the same sense a webhook URL is: anyone holding it can create candidates, so it is generated with `secrets.token_hex` and can be rotated without touching anything else.
Mail to an unknown or retired address is accepted and dropped rather than refused, because a distinct error would confirm which addresses exist.

`POST /inbound/email` is called by the mail provider, not by the app, so it is authenticated with an HMAC-SHA256 signature over the raw body in `X-Rumpun-Signature` and compared in constant time.
Without `RUMPUN_INBOUND_WEBHOOK_SECRET` the endpoint returns `503` rather than running unauthenticated.

Gmail mails a confirmation code to a new forwarding address before it will send anything there.
Rumpun receives that mail, recognises it, stores the code, and shows it in the app, so nobody has to go hunting for it.

Nothing that arrives by email reaches the ledger on its own.
A message becomes a `transaction_candidate` that a person confirms, and the parser leaves a field empty rather than guessing: a missing amount stops the candidate at `needs_input`, while a confident wrong amount would post a wrong number.

Signing in never creates a household. A first-time user has no household and no membership until they either create one through `POST /onboarding/household` or accept an invitation. Auto-creating one would strand an invited family member in an empty ledger of their own, which is why the two steps are separate.

Invitations are matched on the normalized email Google verified at sign-in, so accepting one proves the invitee controls the address that was invited. A partial unique index allows only one pending invitation per address per household; resolved rows stay for the audit trail. An invitation addressed to someone else answers `404`, not `403`, so a wrong guess does not confirm that it exists. Only an owner or admin can invite or revoke, and a second owner cannot be invited.

Google sign-in verifies ID tokens with `google-auth`, configured audience, and accepted Google issuers. It is disabled unless `RUMPUN_GOOGLE_CLIENT_ID` is set. Tests replace only the verifier dependency; no provider token is stored or returned.

Refresh tokens are random opaque values. Only SHA-256 digests are stored. Rotation detects replay and revokes the token family. Access JWTs are short-lived and contain no private or financial data.

The included rate limiter is process-local. It is suitable only as a development and single-process abuse-control seam. Production must enforce shared limits at a gateway or Redis-backed service.

Logs contain request ID, method, route path, status, duration, and lifecycle events. Request bodies, headers, query strings, email content, token values, descriptions, and amounts are intentionally excluded.

Candidate confirmation uses database uniqueness for both the candidate-to-ledger link and `(household_id, operation, idempotency key)`. PostgreSQL transaction isolation and uniqueness are the production concurrency boundary. The application creates one negative account posting and one positive household-equity posting in the same currency, then commits the candidate state, transaction, postings, audit event, and idempotency result atomically.

The Gmail consent, sync, and candidate path is implemented, but public Google verification and deployed credentials are still required before other users can connect.
