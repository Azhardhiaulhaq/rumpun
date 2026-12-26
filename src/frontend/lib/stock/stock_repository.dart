import 'dart:math';

import '../api/auth_repository.dart';

/// What a household good is for. Keys match the API.
class StockGroup {
  const StockGroup(this.key, this.label);
  final String key;
  final String label;

  static const all = [
    StockGroup('bath', 'Mandi & perawatan'),
    StockGroup('clean', 'Cuci & bersih'),
    StockGroup('kitchen', 'Perlengkapan dapur'),
    StockGroup('health', 'Kesehatan'),
    StockGroup('other', 'Lainnya'),
  ];

  static StockGroup of(String? key) =>
      all.firstWhere((group) => group.key == key, orElse: () => all.last);
}

const stockUnits = [
  'pcs',
  'botol',
  'pak',
  'sachet',
  'rol',
  'kotak',
  'tube',
  'kaleng',
  'kg',
  'liter',
];

/// "1,5" with an Indonesian decimal comma; whole numbers stay whole.
String formatQuantity(num value) {
  final rounded = (value * 1000).round() / 1000;
  return rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toString().replaceAll('.', ',');
}

double? parseQuantityInput(String text) {
  final value = double.tryParse(text.trim().replaceAll(',', '.'));
  return value == null || !value.isFinite || value < 0 || value > 99999
      ? null
      : value;
}

class StockListRef {
  const StockListRef({required this.id, required this.name});

  static StockListRef? fromJson(Object? json) => json is Map<String, dynamic>
      ? StockListRef(id: json['id'] as String, name: json['name'] as String)
      : null;

  final String id;
  final String name;
}

enum StockStatus { out, low, ok }

class StockItem {
  const StockItem({
    required this.id,
    required this.name,
    required this.group,
    required this.quantity,
    required this.unit,
    required this.minQuantity,
    this.note,
    this.addedBy,
    this.onList,
  });

  factory StockItem.fromJson(Map<String, dynamic> json) => StockItem(
    id: json['id'] as String,
    name: json['name'] as String,
    group: json['group'] as String,
    quantity: (json['quantity'] as num).toDouble(),
    unit: json['unit'] as String,
    minQuantity: (json['min_quantity'] as num).toDouble(),
    note: json['note'] as String?,
    addedBy: json['added_by'] as String?,
    onList: StockListRef.fromJson(json['on_list']),
  );

  final String id;
  final String name;
  final String group;
  final double quantity;
  final String unit;
  final double minQuantity;
  final String? note;
  final String? addedBy;

  /// The open shopping list that already asks for this item.
  final StockListRef? onList;

  StockStatus get status => quantity <= 0
      ? StockStatus.out
      : quantity <= minQuantity
      ? StockStatus.low
      : StockStatus.ok;

  String get amount => '${formatQuantity(quantity)} $unit';

  StockItem withQuantity(double value) => StockItem(
    id: id,
    name: name,
    group: group,
    quantity: value,
    unit: unit,
    minQuantity: minQuantity,
    note: note,
    addedBy: addedBy,
    onList: onList,
  );
}

class Stock {
  const Stock({required this.items, this.shoppingList});

  factory Stock.fromJson(Map<String, dynamic> json) => Stock(
    items: [
      for (final item in json['items'] as List)
        StockItem.fromJson(item as Map<String, dynamic>),
    ],
    shoppingList: StockListRef.fromJson(json['shopping_list']),
  );

  final List<StockItem> items;

  /// Where "add to the shopping list" will put things; null makes a new list.
  final StockListRef? shoppingList;
}

class StockShopping {
  const StockShopping({required this.stock, required this.added, this.list});
  final Stock stock;
  final List<String> added;
  final StockListRef? list;
}

class StockRepository {
  StockRepository(this.auth);
  final AuthRepository auth;
  final _random = Random.secure();

  /// One key per change, so sending it again cannot apply it twice.
  String newClientId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<Stock> stock() async => Stock.fromJson(
    (await auth.stockRequest('GET', '')) as Map<String, dynamic>,
  );

  Future<StockItem> add(String clientId, Map<String, dynamic> fields) async =>
      StockItem.fromJson(
        (await auth.stockRequest(
              'POST',
              '',
              body: {'client_id': clientId, ...fields},
            ))
            as Map<String, dynamic>,
      );

  Future<StockItem> edit(String id, Map<String, dynamic> changes) async =>
      StockItem.fromJson(
        (await auth.stockRequest('PATCH', '/$id', body: changes))
            as Map<String, dynamic>,
      );

  Future<StockItem> adjust(String id, String clientId, double delta) async =>
      StockItem.fromJson(
        (await auth.stockRequest(
              'POST',
              '/$id/adjust',
              body: {'client_id': clientId, 'delta': delta},
            ))
            as Map<String, dynamic>,
      );

  Future<void> delete(String id) async {
    await auth.stockRequest('DELETE', '/$id');
  }

  /// Without [itemIds], everything low or used up goes on the list.
  Future<StockShopping> toList({List<String>? itemIds}) async {
    final json =
        (await auth.stockRequest(
              'POST',
              '/to-list',
              body: {'item_ids': ?itemIds},
            ))
            as Map<String, dynamic>;
    return StockShopping(
      stock: Stock.fromJson(json),
      added: (json['added'] as List).cast<String>(),
      list: StockListRef.fromJson(json['list']),
    );
  }

  Future<StockItem> moveFromPantry(String pantryItemId) async =>
      StockItem.fromJson(
        (await auth.stockRequest(
              'POST',
              '/from-pantry',
              body: {'pantry_item_id': pantryItemId},
            ))
            as Map<String, dynamic>,
      );
}
