import 'package:flutter/material.dart';

import '../main.dart' show AppColors, describeAuthError;
import '../tunas/tunas.dart';
import 'cookbook.dart';
import 'pantry_repository.dart';

/// Cooking ideas from what is in the pantry, laid out like a cookbook page.
class RecipeIdeasScreen extends StatefulWidget {
  const RecipeIdeasScreen({
    super.key,
    required this.repo,
    required this.canEdit,
  });
  final PantryRepository repo;

  /// Read-only roles can read the household's latest ideas but not ask for
  /// new ones; the server refuses that with `pantry_read_only`.
  final bool canEdit;

  @override
  State<RecipeIdeasScreen> createState() => _RecipeIdeasScreenState();
}

class _RecipeIdeasScreenState extends State<RecipeIdeasScreen> {
  final _note = TextEditingController();
  RecipeSuggestion? _suggestion;
  bool _loadingLatest = true;
  Object? _latestError;
  bool _asking = false;
  String? _askError;
  int _servings = 2;

  @override
  void initState() {
    super.initState();
    _loadLatest();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _loadLatest() async {
    setState(() {
      _loadingLatest = true;
      _latestError = null;
    });
    try {
      final latest = await widget.repo.latestIdeas();
      if (mounted) setState(() => _suggestion = latest);
    } catch (error) {
      if (mounted) setState(() => _latestError = error);
    } finally {
      if (mounted) setState(() => _loadingLatest = false);
    }
  }

  Future<void> _ask() async {
    final note = _note.text.trim();
    setState(() {
      _asking = true;
      _askError = null;
    });
    try {
      final suggestion = await widget.repo.ideas(
        note: note.isEmpty ? null : note,
        servings: _servings,
      );
      if (mounted) setState(() => _suggestion = suggestion);
    } catch (error) {
      if (mounted) setState(() => _askError = describeAuthError(error));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  Future<void> _cooked(Recipe recipe) async {
    final fromPantry = [
      for (final use in recipe.uses)
        if (use.pantryItemId != null) use,
    ];
    final ids = await showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      builder: (_) => _CookedSheet(recipe: recipe, uses: fromPantry),
    );
    if (ids == null || ids.isEmpty || !mounted) return;
    try {
      await widget.repo.consume(ids);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${ids.length} bahan dihapus dari dapur.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(describeAuthError(error))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final suggestion = _suggestion;
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.ink,
        title: const SizedBox.shrink(),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      child: Text('Ide masak', style: serif(28)),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Disusun dari bahan yang tercatat di Dapur.',
                      style: metaStyle,
                    ),
                    if (widget.canEdit) ...[
                      const SizedBox(height: 18),
                      _controls(),
                    ],
                    const SizedBox(height: 8),
                    ..._results(suggestion),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          const Text('Porsi', style: labelStyle),
          IconButton(
            tooltip: 'Kurangi porsi',
            onPressed: _asking || _servings <= 1
                ? null
                : () => setState(() => _servings--),
            icon: const Icon(Icons.remove_rounded),
          ),
          Semantics(
            liveRegion: true,
            label: '$_servings porsi',
            child: ExcludeSemantics(
              child: SizedBox(
                width: 32,
                child: Text(
                  '$_servings',
                  textAlign: TextAlign.center,
                  style: serif(20),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Tambah porsi',
            onPressed: _asking || _servings >= 12
                ? null
                : () => setState(() => _servings++),
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      const SizedBox(height: 8),
      TextField(
        controller: _note,
        enabled: !_asking,
        maxLength: 240,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(
          labelText: 'Mau masak apa? (opsional)',
          hintText: 'mis. tanpa santan, 30 menit',
        ),
      ),
      const SizedBox(height: 6),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          style: clayButton,
          onPressed: _asking ? null : _ask,
          icon: const Icon(Icons.soup_kitchen_outlined, size: 20),
          label: Text(_asking ? 'Sedang mencari…' : 'Cari ide masak'),
        ),
      ),
      if (_asking) ...[
        const SizedBox(height: 14),
        Semantics(
          liveRegion: true,
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: AppColors.forest,
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Membaca isi dapur dan menyusun tiga resep. Biasanya selesai dalam semenit.',
                  style: TextStyle(color: AppColors.mutedInk, height: 1.45),
                ),
              ),
            ],
          ),
        ),
      ],
      if (_askError != null) ...[
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            _askError!,
            style: const TextStyle(
              color: AppColors.deepClay,
              fontWeight: FontWeight.w600,
              height: 1.45,
            ),
          ),
        ),
      ],
    ],
  );

  List<Widget> _results(RecipeSuggestion? suggestion) {
    if (_loadingLatest) {
      return const [
        SizedBox(height: 16),
        TunasNote(
          mood: TunasMood.sleepy,
          title: 'Memuat ide terakhir…',
          message: 'Sebentar, Tunas membuka catatan resep rumah.',
        ),
      ];
    }
    if (suggestion == null && _latestError != null) {
      return [
        const SizedBox(height: 16),
        TunasNote(
          mood: TunasMood.puzzled,
          title: 'Ide terakhir belum termuat',
          message: describeAuthError(_latestError!),
          action: 'Coba lagi',
          actionIcon: Icons.refresh_rounded,
          onAction: _loadLatest,
        ),
      ];
    }
    if (suggestion == null) {
      return [
        const SizedBox(height: 16),
        TunasNote(
          mood: TunasMood.idle,
          title: 'Belum ada ide masak',
          message: widget.canEdit
              ? 'Atur porsi dan keinginan, lalu tekan Cari ide masak.'
              : 'Belum ada yang mencari ide masak di rumah ini.',
        ),
      ];
    }
    final by = suggestion.createdBy;
    final when =
        '${shortDate(suggestion.createdAt)}, ${clock(suggestion.createdAt)}';
    return [
      const SizedBox(height: 18),
      Text(
        by == null ? 'Ide dari $when' : 'Ide dari $when, $by',
        style: metaStyle,
      ),
      if (suggestion.note != null) ...[
        const SizedBox(height: 2),
        Text('Permintaan: ${suggestion.note}', style: metaStyle),
      ],
      for (final (index, recipe) in suggestion.recipes.indexed) ...[
        SizedBox(height: index == 0 ? 28 : 48),
        if (index > 0) ...[
          const Divider(height: 1, thickness: 1, color: AppColors.hairline),
          const SizedBox(height: 40),
        ],
        RecipeView(recipe: recipe),
        if (widget.canEdit &&
            recipe.uses.any((use) => use.pantryItemId != null)) ...[
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _cooked(recipe),
              icon: const Icon(Icons.check_rounded, size: 20),
              label: const Text('Sudah dimasak'),
            ),
          ),
        ],
      ],
    ];
  }
}

const _difficulty = {'mudah': 'Mudah', 'sedang': 'Sedang', 'sulit': 'Sulit'};

/// One recipe, set like the reference spread: centred title between short
/// rules, a facts row, the ingredient block, and the method.
class RecipeView extends StatelessWidget {
  const RecipeView({super.key, required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context) {
    final ingredients = _Ingredients(recipe: recipe);
    final steps = _Steps(steps: recipe.steps);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _ShortRule(),
        const SizedBox(height: 14),
        Semantics(
          header: true,
          child: Text(
            recipe.title,
            textAlign: TextAlign.center,
            style: serif(24),
          ),
        ),
        const SizedBox(height: 14),
        const _ShortRule(),
        if (recipe.summary.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            recipe.summary,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.mutedInk,
              height: 1.5,
              fontSize: 15,
            ),
          ),
        ],
        const SizedBox(height: 18),
        FactsRow([
          Fact(Icons.restaurant_outlined, 'Porsi', '${recipe.servings}'),
          Fact(Icons.soup_kitchen_outlined, 'Cara', recipe.method),
          Fact(Icons.schedule_outlined, 'Menit', '${recipe.minutes}'),
          Fact(
            Icons.signal_cellular_alt_outlined,
            'Tingkat',
            _difficulty[recipe.difficulty] ?? recipe.difficulty,
          ),
        ]),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth >= 600
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 260, child: ingredients),
                    const SizedBox(width: 28),
                    Expanded(child: steps),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [ingredients, const SizedBox(height: 22), steps],
                ),
        ),
      ],
    );
  }
}

class _ShortRule extends StatelessWidget {
  const _ShortRule();
  @override
  Widget build(BuildContext context) => Center(
    child: Container(width: 48, height: 1, color: AppColors.line),
  );
}

class _Ingredients extends StatelessWidget {
  const _Ingredients({required this.recipe});
  final Recipe recipe;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
    decoration: BoxDecoration(
      color: AppColors.paper,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text('Bahan', style: serif(18))),
        const SizedBox(height: 8),
        for (final use in recipe.uses)
          _IngredientLine(use: use, tag: 'dari dapur'),
        for (final use in recipe.extra)
          _IngredientLine(use: use, tag: 'perlu ada'),
      ],
    ),
  );
}

class _IngredientLine extends StatelessWidget {
  const _IngredientLine({required this.use, required this.tag});
  final RecipeUse use;
  final String tag;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: use.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (use.amount.isNotEmpty) TextSpan(text: ', ${use.amount}'),
              ],
            ),
            style: const TextStyle(color: AppColors.ink, height: 1.4),
          ),
          Text(
            tag,
            style: const TextStyle(color: AppColors.mutedInk, fontSize: 12.5),
          ),
        ],
      ),
    ),
  );
}

class _Steps extends StatelessWidget {
  const _Steps({required this.steps});
  final List<String> steps;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(header: true, child: Text('Cara membuat', style: serif(18))),
      const SizedBox(height: 8),
      for (final (index, step) in steps.indexed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 28,
                child: Text(
                  '${index + 1}.',
                  style: serif(16, color: AppColors.mutedInk),
                ),
              ),
              Expanded(
                child: Text(
                  step,
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 15,
                    height: 1.55,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

/// Picks which pantry items the cooked recipe used up.
class _CookedSheet extends StatefulWidget {
  const _CookedSheet({required this.recipe, required this.uses});
  final Recipe recipe;
  final List<RecipeUse> uses;
  @override
  State<_CookedSheet> createState() => _CookedSheetState();
}

class _CookedSheetState extends State<_CookedSheet> {
  late final Set<String> _picked = {
    for (final use in widget.uses) use.pantryItemId!,
  };

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 4),
        child: Text('Sudah dimasak', style: serif(22)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
        child: Text(
          'Centang bahan ${widget.recipe.title} yang sudah habis. Bahan itu dihapus dari Dapur.',
          style: const TextStyle(color: AppColors.mutedInk, height: 1.45),
        ),
      ),
      Flexible(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 22),
          children: [
            for (final use in widget.uses)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: AppColors.forest,
                value: _picked.contains(use.pantryItemId),
                onChanged: (value) => setState(() {
                  if (value ?? false) {
                    _picked.add(use.pantryItemId!);
                  } else {
                    _picked.remove(use.pantryItemId);
                  }
                }),
                title: Text(
                  use.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: use.amount.isEmpty
                    ? null
                    : Text(
                        use.amount,
                        style: const TextStyle(color: AppColors.mutedInk),
                      ),
              ),
          ],
        ),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 16),
          child: FilledButton(
            onPressed: _picked.isEmpty
                ? null
                : () => Navigator.pop(context, _picked.toList()),
            child: Text(
              _picked.isEmpty
                  ? 'Pilih bahan dulu'
                  : 'Hapus ${_picked.length} bahan dari dapur',
            ),
          ),
        ),
      ),
    ],
  );
}
