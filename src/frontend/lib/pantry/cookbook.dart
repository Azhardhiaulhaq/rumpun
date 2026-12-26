import 'package:flutter/material.dart';

import '../main.dart' show AppColors;
import '../tunas/tunas.dart';

/// Shared pieces of the "household cookbook" look used by Daftar and Dapur:
/// serif names on a white page, hairline rules, and facts rows of line icons.
/// See DESIGN.md, "Daftar and Dapur direction".

const apricot = Color(0xFFFFE9DB);

Duration motion(BuildContext context, int ms) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

TextStyle serif(double size, {Color color = AppColors.ink}) => TextStyle(
  fontFamily: 'NotoSerif',
  fontWeight: FontWeight.w700,
  fontSize: size,
  height: 1.2,
  color: color,
);

/// Small label above a group: Noto Sans 12 bold with modest tracking.
const labelStyle = TextStyle(
  color: AppColors.mutedInk,
  fontSize: 12,
  fontWeight: FontWeight.w700,
  letterSpacing: .6,
);

const metaStyle = TextStyle(color: AppColors.mutedInk, fontSize: 13.5);

const hairlineBorder = Border(bottom: BorderSide(color: AppColors.hairline));

final clayButton = FilledButton.styleFrom(
  backgroundColor: AppColors.clay,
  foregroundColor: Colors.white,
  minimumSize: const Size(48, 48),
  textStyle: _buttonText,
);

final apricotButton = FilledButton.styleFrom(
  backgroundColor: apricot,
  foregroundColor: AppColors.deepClay,
  minimumSize: const Size(48, 48),
  textStyle: _buttonText,
);

/// The two full-width actions at the top of Dapur and Stok: clay for the main
/// one, a forest outline for adding by hand.
final wideClayButton = FilledButton.styleFrom(
  backgroundColor: AppColors.clay,
  foregroundColor: Colors.white,
  disabledBackgroundColor: AppColors.paper,
  disabledForegroundColor: AppColors.mutedInk,
  minimumSize: const Size.fromHeight(54),
  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  textStyle: _buttonText,
);

final wideForestOutline = OutlinedButton.styleFrom(
  foregroundColor: AppColors.forest,
  minimumSize: const Size.fromHeight(50),
  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
  side: const BorderSide(color: AppColors.forest),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  textStyle: _buttonText,
);

/// The one filled action that closes a sheet.
final sheetButton = FilledButton.styleFrom(
  backgroundColor: AppColors.forest,
  foregroundColor: Colors.white,
  minimumSize: const Size(48, 52),
  textStyle: _buttonText,
);

ButtonStyle textAction([Color color = AppColors.forest]) =>
    TextButton.styleFrom(
      foregroundColor: color,
      minimumSize: const Size(48, 48),
      textStyle: _buttonText,
    );

// Named here because the app theme leaves the family out of button styles.
const _buttonText = TextStyle(
  fontFamily: 'NotoSans',
  fontSize: 15,
  fontWeight: FontWeight.w700,
);

/// A fade-and-rise page transition, instant under reduced motion.
Route<T> cookbookRoute<T>(BuildContext context, Widget page) =>
    PageRouteBuilder<T>(
      transitionDuration: motion(context, 320),
      reverseTransitionDuration: motion(context, 240),
      pageBuilder: (_, _, _) => page,
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .06),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.label, {super.key, this.trailing});
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 4),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        Semantics(
          header: true,
          child: Text(label, style: labelStyle),
        ),
        ?trailing,
      ],
    ),
  );
}

/// One column of a facts row: a line icon over a small label and a value.
class Fact {
  const Fact(this.icon, this.label, this.value);
  final IconData icon;
  final String label;
  final String value;
}

class FactsRow extends StatelessWidget {
  const FactsRow(this.facts, {super.key});
  final List<Fact> facts;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 14),
    decoration: const BoxDecoration(
      border: Border.symmetric(
        horizontal: BorderSide(color: AppColors.hairline),
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final fact in facts)
          Expanded(
            child: MergeSemantics(
              child: Column(
                children: [
                  Icon(fact.icon, color: AppColors.moss, size: 24),
                  const SizedBox(height: 6),
                  Text(
                    fact.label,
                    textAlign: TextAlign.center,
                    style: labelStyle,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    fact.value,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.ink,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

/// Tunas plus a short explanation: only for empty, loading, and error states.
class TunasNote extends StatelessWidget {
  const TunasNote({
    super.key,
    required this.mood,
    required this.title,
    required this.message,
    this.basket = false,
    this.action,
    this.actionIcon = Icons.add,
    this.onAction,
  });
  final TunasMood mood;
  final String title;
  final String message;
  final bool basket;
  final String? action;
  final IconData actionIcon;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
      decoration: BoxDecoration(
        color: AppColors.paper,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Tunas(size: 140, mood: mood, inBasket: basket),
          const SizedBox(height: 8),
          Text(title, textAlign: TextAlign.center, style: serif(19)),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.mutedInk, height: 1.5),
          ),
          if (action != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              style: apricotButton,
              onPressed: onAction,
              icon: Icon(actionIcon, size: 20),
              label: Text(action!),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Kulkas / Freezer / Rak as three chips. Chips wrap on a narrow phone with
/// large text where a segmented bar would not fit.
class StorageChoice extends StatelessWidget {
  const StorageChoice({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final String value;
  final ValueChanged<String>? onChanged;

  static const options = [
    ('fridge', 'Kulkas', Icons.kitchen_outlined),
    ('freezer', 'Freezer', Icons.ac_unit_outlined),
    ('shelf', 'Rak', Icons.inventory_2_outlined),
  ];

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final (key, label, icon) in options)
        ChoiceChip(
          materialTapTargetSize: MaterialTapTargetSize.padded,
          showCheckmark: false,
          avatar: Icon(icon, size: 18, color: AppColors.forest),
          label: Text(label),
          selected: value == key,
          selectedColor: AppColors.paleMoss,
          backgroundColor: Colors.white,
          side: BorderSide(
            color: value == key ? AppColors.forest : AppColors.hairline,
          ),
          labelStyle: const TextStyle(
            color: AppColors.ink,
            fontWeight: FontWeight.w600,
          ),
          onSelected: onChanged == null ? null : (_) => onChanged!(key),
        ),
    ],
  );
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'Mei',
  'Jun',
  'Jul',
  'Agu',
  'Sep',
  'Okt',
  'Nov',
  'Des',
];

/// "25 Okt", with the year only when it is not this year.
String shortDate(DateTime date) {
  final base = '${date.day} ${_months[date.month - 1]}';
  return date.year == DateTime.now().year ? base : '$base ${date.year}';
}

String clock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}.${time.minute.toString().padLeft(2, '0')}';
