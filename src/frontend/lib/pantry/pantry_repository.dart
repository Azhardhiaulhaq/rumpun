import 'dart:math';

import '../api/auth_repository.dart';

/// Where a pantry item is kept. Keys match the API.
class PantryStorage {
  const PantryStorage(this.key, this.label);
  final String key;
  final String label;

  static const fridge = PantryStorage('fridge', 'Kulkas');
  static const freezer = PantryStorage('freezer', 'Freezer');
  static const shelf = PantryStorage('shelf', 'Rak');
  static const all = [fridge, freezer, shelf];

  static PantryStorage of(String key) =>
      all.firstWhere((s) => s.key == key, orElse: () => fridge);
}

/// A calendar date with no time, as the API sends `YYYY-MM-DD`.
DateTime _date(String value) {
  final parsed = DateTime.parse(value);
  return DateTime(parsed.year, parsed.month, parsed.day);
}

String isoDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

DateTime today() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

/// Calendar days from [from] to [to], immune to daylight-saving hours.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

class PantryItem {
  const PantryItem({
    required this.id,
    required this.clientId,
    required this.name,
    this.quantity,
    required this.storage,
    required this.storedOn,
    this.useBy,
    this.note,
    this.addedBy,
    required this.createdAt,
  });

  factory PantryItem.fromJson(Map<String, dynamic> json) => PantryItem(
    id: json['id'] as String,
    clientId: json['client_id'] as String,
    name: json['name'] as String,
    quantity: json['quantity'] as String?,
    storage: json['storage'] as String,
    storedOn: _date(json['stored_on'] as String),
    useBy: json['use_by'] == null ? null : _date(json['use_by'] as String),
    note: json['note'] as String?,
    addedBy: json['added_by'] as String?,
    createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
  );

  final String id;
  final String clientId;
  final String name;
  final String? quantity;
  final String storage;
  final DateTime storedOn;
  final DateTime? useBy;
  final String? note;
  final String? addedBy;
  final DateTime createdAt;

  /// Whole days since it was put away; never negative.
  int ageDays([DateTime? now]) => max(0, daysBetween(storedOn, now ?? today()));
}

class RecipeUse {
  const RecipeUse({this.pantryItemId, required this.name, required this.amount});

  factory RecipeUse.fromJson(Map<String, dynamic> json) => RecipeUse(
    pantryItemId: json['pantry_item_id'] as String?,
    name: json['name'] as String,
    amount: json['amount'] as String? ?? '',
  );

  final String? pantryItemId;
  final String name;
  final String amount;
}

class Recipe {
  const Recipe({
    required this.title,
    required this.summary,
    required this.minutes,
    required this.servings,
    required this.difficulty,
    required this.method,
    required this.uses,
    required this.extra,
    required this.steps,
  });

  factory Recipe.fromJson(Map<String, dynamic> json) => Recipe(
    title: json['title'] as String,
    summary: json['summary'] as String? ?? '',
    minutes: json['minutes'] as int,
    servings: json['servings'] as int,
    difficulty: json['difficulty'] as String,
    method: json['method'] as String,
    uses: [
      for (final use in json['uses'] as List)
        RecipeUse.fromJson(use as Map<String, dynamic>),
    ],
    extra: [
      for (final use in json['extra'] as List)
        RecipeUse.fromJson(use as Map<String, dynamic>),
    ],
    steps: (json['steps'] as List).cast<String>(),
  );

  final String title;
  final String summary;
  final int minutes;
  final int servings;
  final String difficulty;
  final String method;
  final List<RecipeUse> uses;
  final List<RecipeUse> extra;
  final List<String> steps;
}

class RecipeSuggestion {
  const RecipeSuggestion({
    required this.id,
    required this.createdAt,
    this.createdBy,
    this.note,
    required this.servings,
    required this.recipes,
  });

  factory RecipeSuggestion.fromJson(Map<String, dynamic> json) =>
      RecipeSuggestion(
        id: json['id'] as String,
        createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
        createdBy: json['created_by'] as String?,
        note: json['note'] as String?,
        servings: json['servings'] as int,
        recipes: [
          for (final recipe in json['recipes'] as List)
            Recipe.fromJson(recipe as Map<String, dynamic>),
        ],
      );

  final String id;
  final DateTime createdAt;
  final String? createdBy;
  final String? note;
  final int servings;
  final List<Recipe> recipes;
}

class PantryRepository {
  PantryRepository(this.auth);
  final AuthRepository auth;
  final _random = Random.secure();

  /// The model reads the whole pantry and writes three recipes; that takes
  /// far longer than an ordinary request.
  static const ideasTimeout = Duration(seconds: 100);

  /// A per-add key so a retry on a weak connection never creates a twin.
  String newClientId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  List<PantryItem> _items(Object? json) => [
    for (final item in (json as Map<String, dynamic>)['items'] as List)
      PantryItem.fromJson(item as Map<String, dynamic>),
  ];

  Future<List<PantryItem>> items() async =>
      _items(await auth.pantryRequest('GET', ''));

  Future<PantryItem> add({
    required String clientId,
    required String name,
    String? quantity,
    required String storage,
    required DateTime storedOn,
    DateTime? useBy,
    String? note,
  }) async => PantryItem.fromJson(
    (await auth.pantryRequest(
          'POST',
          '',
          body: {
            'client_id': clientId,
            'name': name,
            'quantity': quantity,
            'storage': storage,
            'stored_on': isoDate(storedOn),
            'use_by': useBy == null ? null : isoDate(useBy),
            'note': note,
          },
        ))
        as Map<String, dynamic>,
  );

  Future<PantryItem> update(String id, Map<String, dynamic> changes) async =>
      PantryItem.fromJson(
        (await auth.pantryRequest('PATCH', '/$id', body: changes))
            as Map<String, dynamic>,
      );

  Future<void> delete(String id) async {
    await auth.pantryRequest('DELETE', '/$id');
  }

  /// Removes what was cooked and returns what is left.
  Future<List<PantryItem>> consume(List<String> ids) async => _items(
    await auth.pantryRequest('POST', '/consume', body: {'item_ids': ids}),
  );

  Future<RecipeSuggestion> ideas({String? note, required int servings}) async =>
      RecipeSuggestion.fromJson(
        (await auth.pantryRequest(
              'POST',
              '/ideas',
              body: {'note': ?note, 'servings': servings},
              timeout: ideasTimeout,
            ))
            as Map<String, dynamic>,
      );

  Future<RecipeSuggestion?> latestIdeas() async {
    final json =
        (await auth.pantryRequest('GET', '/ideas/latest'))
            as Map<String, dynamic>;
    final suggestion = json['suggestion'];
    return suggestion == null
        ? null
        : RecipeSuggestion.fromJson(suggestion as Map<String, dynamic>);
  }
}
