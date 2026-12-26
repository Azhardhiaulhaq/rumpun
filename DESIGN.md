# Rumpun design direction

Identity: a shared household app that treats family life as something tended together, with finance as one grouped area.

Personality: grounded, reassuring, candid, and practical.
Never glossy or bank-corporate.

Palette:
- Forest `#234B38` for small identity anchors and selected navigation, not large filled surfaces.
- Sage `#EDF2ED` for the household balance and slate `#354C60` for financial values.
- Apricot `#FFE9DB` with deep clay text for the recording action.
- Moss `#6F8265` for supporting information.
- Clay `#A44B2B` as the single attention accent, darkened to keep white action labels above WCAG AA.
- White `#FFFFFF`, soft neutral `#F5F7F5`, and ink `#20251F` for readable surfaces.
- Forest-tinted backgrounds separate supporting information without heavy borders.

Noto Sans keeps Indonesian controls and financial values readable.
Daftar and Dapur use Noto Serif for editorial titles.

Mood: clean white surfaces, strong ink, restrained botanical linework, and flat surfaces.

Identity motif: one continuous branch line that joins leaf-shaped nodes, representing people and financial accounts sharing one root.

Dial: ENERGY 2 / RHYTHM 2 / MOTION 2

Theme policy: preserve the existing light-only app for this redesign.
Additional dark-mode scope needs a separate product decision.

Motion: short navigation and expansion transitions explain hierarchy and state changes.
Respect the platform reduced-motion setting.

## Everyday navigation

Beranda opens with the branch mark, household name and profile so the couple can recognise their shared space without scrolling past a roster.
The sage balance panel groups assets, this month’s spending, net cash flow and the apricot Catat uang action.
Sisa bulan ini is income less expenses in the household currency.
Keep a separate family budget line beside this monthly information so the spending limit and net cash flow stay distinct.
Pending email reviews and unpaid bills appear as direct actions only when there is something to handle.
The shopping preview names the list with the most outstanding items and opens that list directly.
The count and preview belong to the same list, while Daftar still opens the full collection.
Members, invitations and location sit below these everyday tasks.
The location row explains that sharing starts only when the user initiates it.
Keep the primary actions at least 48 logical pixels high and allow labels to wrap.
Use 16 to 20 logical pixels at page edges and 8 to 16 between related groups to preserve room for the list preview.
The bottom navigation has four destinations: Beranda, Keuangan, Lokasi, and Daftar.
Daftar holds shared checklists, free-form notes and Dapur.
Apricot marks both the list creation and recording actions.
Slate carries financial values and forest marks the household identity.
The white bottom navigation reduces the amount of solid green on screen.
Financial detail expansion uses a short size transition and rotating chevron to explain the content change, disabled when reduced motion is requested.
The branch mark identifies the household and the basket version of Tunas identifies shared shopping.
The person-plus icon opens invitations and the location chevron opens the map.
Functional Material icons identify destinations and account types, not decoration.
Reserve elevation for sheets and dialogs.
Separate list groups with whitespace.
Controls use 12–14 logical-pixel corners, containers 16–20, and avatars remain circular.

## Daftar and Dapur direction (user reference: printed cookbook spread)

Source: the user's reference image of an open cookbook page (white paper, serif recipe title, hairline rules, a row of four line-icon facts, a grey ingredient column beside the method text).
Purpose: Daftar and Dapur are about food and the household's kitchen, so they read like a household cookbook rather than an app dashboard.

- Ground: white page; the grey ingredient column becomes soft neutral `#F5F7F5` blocks, flat, no shadow.
- Type: Noto Serif Bold for page titles, list names, item names in the pantry, and recipe titles; Noto Sans for metadata, controls, and body steps.
  Small caps-like labels use Noto Sans 12 bold with modest tracking (0.6), never wide-tracked.
- Rules: 1px hairline `#E4E0D8` separates rows and sections instead of tinted cards; a short centred rule sits above and below a recipe title like the reference.
- Facts row: recipe and pantry facts sit in a row of up to four columns, each a functional line icon over a small label and a value (Porsi, Cara, Menit, Tingkat; Kulkas, Freezer, Rak).
  Icon colour moss; values ink.
- Accent: clay marks Cari ide masak; apricot keeps marking create/add actions as before.
  Checking a purchase adds it to Dapur automatically, with no separate transfer button.
- List covers keep their chosen icon and tint, shrunk to a 40px square tile beside the serif name; tint no longer floods cards or headers.
- No food photography or generated illustrations: there are no real photos to show.
  Tunas appears in empty and error states and carries the shopping basket on Beranda.
- Motion: no staggered entrance animations or bounce; only check state changes and page transitions, disabled under reduced motion.
- Controls 12px radius, blocks 16px, list rows square to the rules.
- Daftar builds its selector and retained pages from the same ordered list.
  Belanja, Dapur and Stok each get an equal share, and labels stop growing at 1.3x text so no word breaks inside its segment.
  Sage fill, a forest outline and bold text distinguish the selection without relying on colour alone.
- Dapur actions align to both page margins: full-width clay Cari ide masak is primary; full-width forest-outline Tambah bahan sits below as secondary.
  Both use 12px corners, 50–54px minimum height and natural text wrapping.
  No decorative cooking icon; the plus identifies ingredient creation.
  Disabled cooking uses readable muted ink on neutral until ingredients exist.
- Stok follows Dapur's page: serif names, hairline rules, flat rows.
  Each row carries a 48px minus and plus beside the count, because using one is the daily action.
  Goods to buy come first, and rows keep their place until the next refresh so a second tap never lands on another item.
- Pindai struk belanja is one neutral row, the same in all three views, and sits after the list in Stok.
  The review puts doubtful lines first and keeps one clay save button pinned; apricot blocks mark only what needs attention.

## Keuangan revamp direction (minimalist household ledger)

Purpose: make daily recording, email candidate triage, account inspection, debt tracking, and category maintenance effortless on a phone while preserving Rumpun's warm botanical and playful Tunas identity.

- Keuangan keeps Ringkasan, Riwayat, Tinjau, Akun & aset, Utang and Tagihan visible together to remove the need for sideways scrolling.
  Phone layouts use two rows of three, switching to three rows of two for larger text and a single row on wide screens.
  The pending count beside Tinjau identifies work awaiting a decision.
  A single apricot Catat action stays in the header on Ringkasan, Riwayat and Akun & aset so it never covers amounts or list actions.
  Previously visited views retain their search, filters and scroll position.
  Explicit jumps from account or category details start a new scoped history.
- Ringkasan shows assets, month controls and cash flow before the budget card, followed by open debts, upcoming bills, Pindah dana and Kategori.
  Cash flow switches from columns to labelled rows when amounts would be cut off.
  Tagihan shows unpaid bills before the action to create a new one so payment is within easy reach.
- Recording: one unified bottom sheet with a three-way inset selector (Keluar, Masuk, Pindah), large tabular-figure amount field with quick Rp shortcuts, horizontal account chips plus searchable grouped account picker, wrap category chips with inline quick-add, and rare types (Pengembalian, Saldo awal, Koreksi) tucked in an overflow menu.
- Tinjau: candidates auto-group by matched source account (falling back to issuer when unassigned) with collapsible headers, one-tap group acceptance for ready items, multi-select bulk actions (Terima, Atur, Duplikat, Tolak), and a single Edit & Confirm bottom sheet on tap so fixing descriptions or categories never spans multiple pages.
- Utang & piutang: dedicated tracker kept separate from Total aset so liquid balances never read negative, paired with a calm net-worth summary line on Ringkasan and a content-driven active-debt progress card.
  Supports recording new repayments from an account, linking existing ledger transactions without double-charging, or manual entries.
- Riwayat & Akun: Riwayat pairs search with account, category, and type filter pills and groups entries by calendar day with account and category metadata on each row.
  Tapping an account in Akun & aset opens an Account Detail sheet showing balance, actions (Catat, Ubah saldo/Catat nilai, Ubah nama, Hapus/Arsipkan), the last five transactions, and a jump to filtered Riwayat.
- Categories: Pengeluaran and Pemasukan tabs as hairline rows with full add, rename, and safe delete with transaction reassignment.
  Budgets live in Anggaran, never on a single category.
  Ringkasan renders monthly category spending as a donut chart with centered total and percentage breakdown.
- Typography and contrast: Noto Sans with tabular figures for aligned financial columns; target WCAG AA contrast of 4.5:1 for body text and 3:1 for large text; no decorative emoji, no em dashes, no glassmorphism or glow.

## Anggaran and weekly review direction

Purpose: let the couple sit down once a week and agree on what to change, without reading a ledger.

- Anggaran is one monthly cap split into pots, and one catch-all pot takes everything the others leave, so the pots always add up to what was really spent.
- The remaining amount is the largest figure, because "how much is left" is the question people open the page with.
- Every budget bar carries a thin ink tick for today, so a bar can be read against the month: 70% used is fine on the 25th and a problem on the 5th.
- Bills paid once a month have no tick, because pace means nothing for them.
- Forest fills a bar that is on track and clay fills one at 90% or more, always with the words Sisa or Lewat beside it.
- A target such as Sedekah is never shown in clay and never praised for being low.
- Setting a budget happens on one page with an amount beside every pot and a running line that says what is still to be divided.
- Evaluasi mingguan reads top to bottom as one sentence, the week's seven bars, then Yang berjalan baik, Yang meleset, and Yang perlu dijaga.
- Every sentence names a pot, an amount, and where possible the single purchase behind it.
- The daily chart has one series, so it uses one hue with the selected day darker, and a line for the even daily share.
- The export is an A4 report with the same order and words as the screen, plus a CSV with plain numbers.
