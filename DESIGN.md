# Rumpun design direction

Identity: a shared household app that treats family life as something tended together, with finance as one grouped area.

Personality: grounded, reassuring, candid, and practical.
Never glossy or bank-corporate.

Palette:
- Forest `#234B38` for small identity anchors and selected navigation, not large filled surfaces.
- Sage `#EDF2ED` for the family card and slate `#354C60` for financial values.
- Apricot `#FFE9DB` with deep clay text for the recording action.
- Moss `#6F8265` for supporting information.
- Clay `#A44B2B` as the single attention accent, darkened to keep white action labels above WCAG AA.
- White `#FFFFFF`, soft neutral `#F5F7F5`, and ink `#20251F` for readable surfaces.
- Forest-tinted backgrounds separate supporting information without heavy borders.

Typography: Noto Sans throughout, with strong weight and size hierarchy to keep Indonesian labels and financial values readable.

Mood: clean white surfaces, strong ink, restrained botanical linework, and flat surfaces.

Identity motif: one continuous branch line that joins leaf-shaped nodes, representing people and financial accounts sharing one root.

Dial: ENERGY 2 / RHYTHM 2 / MOTION 2

Theme policy: preserve the existing light-only app for this redesign.
Additional dark-mode scope needs a separate product decision.

Motion: short navigation and expansion transitions explain hierarchy and state changes.
Respect the platform reduced-motion setting.

Layout: Beranda contains exactly three sections: household name and real members with invitation access, one financial summary card including review access and recording, then compact location coming-soon content.
Use compact member rows rather than large greetings or a separate review card.
Keuangan contains Ringkasan, Riwayat, Tinjau, and Akun & aset, keeping detailed finance tools out of the household overview.
The bottom navigation has four destinations: Beranda, Keuangan, Lokasi, and Daftar.
Daftar holds shared checklists and free-form notes; apricot marks its create and add actions, matching the recording action.
Apricot marks the recording action; slate carries financial values and forest marks the household identity.
The white bottom navigation reduces the amount of solid green on screen.
Financial detail expansion uses a short size transition and rotating chevron to explain the content change, disabled when reduced motion is requested.
Use the existing branch mark, real member initials, and relevant home, wallet, invitation, and location icons instead of unrelated imagery.
Functional Material icons identify destinations and account types, not decoration.
Reserve elevation for sheets and dialogs; separate list groups with whitespace.
Controls use 12–14 logical-pixel corners, containers 16–20, and avatars remain circular.

## Daftar and Dapur direction (user reference: printed cookbook spread)

Source: the user's reference image of an open cookbook page (white paper, serif recipe title, hairline rules, a row of four line-icon facts, a grey ingredient column beside the method text).
Purpose: Daftar and Dapur are about food and the household's kitchen, so they read like a household cookbook rather than an app dashboard.

- Ground: white page; the grey ingredient column becomes soft neutral `#F5F7F5` blocks, flat, no shadow.
- Type: Noto Serif Bold for page titles, list names, item names in the pantry, and recipe titles; Noto Sans for metadata, controls, and body steps. Small caps-like labels use Noto Sans 12 bold with modest tracking (0.6), never wide-tracked.
- Rules: 1px hairline `#E4E0D8` separates rows and sections instead of tinted cards; a short centred rule sits above and below a recipe title like the reference.
- Facts row: recipe and pantry facts sit in a row of up to four columns, each a functional line icon over a small label and a value (Porsi, Cara, Menit, Tingkat; Kulkas, Freezer, Rak). Icon colour moss; values ink.
- Accent: clay marks Cari ide masak; apricot keeps marking create/add actions as before. Checking a purchase adds it to Dapur automatically, with no separate transfer button.
- List covers keep their chosen icon and tint, shrunk to a 40px square tile beside the serif name; tint no longer floods cards or headers.
- No food photography or generated illustrations: there are no real photos to show. Tunas appears only in empty and error states.
- Motion: no staggered entrance animations or bounce; only check state changes and page transitions, disabled under reduced motion.
- Controls 12px radius, blocks 16px, list rows square to the rules.
- Daftar navigation is a compact, side-by-side inset selector, never stacked full-width underlines. Belanja & catatan, Dapur, and Stok share the width 3:2:2; labels wrap between words and stop growing at 1.3x text so no word breaks inside its segment. Sage fill, forest outline and bold text identify the selected segment without relying on colour alone. The neutral shared track groups the three views; no shadow or decorative icons.
- Dapur actions align to both page margins: full-width clay Cari ide masak is primary; full-width forest-outline Tambah bahan sits below as secondary. Both use 12px corners, 50–54px minimum height and natural text wrapping. No decorative cooking icon; the plus identifies ingredient creation. Disabled cooking uses readable muted ink on neutral until ingredients exist.
- Stok follows Dapur's page: serif names, hairline rules, flat rows. Each row carries a 48px minus and plus beside the count, because using one is the daily action. Goods to buy come first, and rows keep their place until the next refresh so a second tap never lands on another item.
- Pindai struk belanja is one neutral row, the same in all three views, and sits after the list in Stok. The review puts doubtful lines first and keeps one clay save button pinned; apricot blocks mark only what needs attention.

## Keuangan revamp direction (minimalist household ledger)

Purpose: make daily recording, email candidate triage, account inspection, debt tracking, and category maintenance effortless on a phone while preserving Rumpun's warm botanical and playful Tunas identity.

- Navigation: Keuangan holds five horizontal inset tabs (Ringkasan, Riwayat, Tinjau, Akun & aset, Utang). A single apricot floating Catat button sits on Ringkasan, Riwayat, and Akun & aset so recording is always one tap away without colliding with Tinjau's bulk bar or Utang's primary CTA.
- Recording: one unified bottom sheet with a three-way inset selector (Keluar, Masuk, Pindah), large tabular-figure amount field with quick Rp shortcuts, horizontal account chips plus searchable grouped account picker, wrap category chips with inline quick-add, and rare types (Pengembalian, Saldo awal, Koreksi) tucked in an overflow menu.
- Tinjau: candidates auto-group by matched source account (falling back to issuer when unassigned) with collapsible headers, one-tap group acceptance for ready items, multi-select bulk actions (Terima, Atur, Duplikat, Tolak), and a single Edit & Confirm bottom sheet on tap so fixing descriptions or categories never spans multiple pages.
- Utang & piutang: dedicated tracker kept separate from Total aset so liquid balances never read negative, paired with a calm net-worth summary line on Ringkasan and a content-driven active-debt progress card. Supports recording new repayments from an account, linking existing ledger transactions without double-charging, or manual entries.
- Riwayat & Akun: Riwayat pairs search with account, category, and type filter pills and groups entries by calendar day with account and category metadata on each row. Tapping an account in Akun & aset opens an Account Detail sheet showing balance, actions (Catat, Ubah saldo/Catat nilai, Ubah nama, Hapus/Arsipkan), the last five transactions, and a jump to filtered Riwayat.
- Categories: Pengeluaran and Pemasukan tabs with full add, rename, budget edit, and safe delete with transaction reassignment. Ringkasan renders monthly category spending as a donut chart with centered total and percentage breakdown.
- Typography and contrast: Noto Sans with tabular figures for aligned financial columns; all text pairings verified >= 5.5:1 WCAG AA; no decorative emoji, no em dashes, no glassmorphism or glow.
