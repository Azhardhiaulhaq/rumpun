import '../api/auth_repository.dart';
import '../api/models.dart';
import '../pantry/pantry_repository.dart' show isoDate;

class BudgetCategory {
  const BudgetCategory({
    required this.id,
    required this.name,
    this.spentAtomic = 0,
    this.assigned = false,
  });

  factory BudgetCategory.fromJson(Map<String, dynamic> json) => BudgetCategory(
    id: json['id'] as String,
    name: json['name'] as String,
    spentAtomic: json['spent_atomic'] as int,
    assigned: json['assigned'] as bool,
  );

  final String id;
  final String name;
  final int spentAtomic;

  /// False when the category only fell through to the catch-all pot.
  final bool assigned;
}

/// How a pot is judged. Names match the API.
enum PotKind {
  /// Spent bit by bit, so the weekly review holds it to a weekly share.
  daily,

  /// A bill paid once a month.
  monthly,

  /// Money the household wants to give or set aside; reaching it is good.
  goal,
}

enum BudgetLevel { ok, near, over }

BudgetLevel budgetLevel(int spent, int limit, int nearPercent) => spent >= limit
    ? BudgetLevel.over
    : spent * 100 >= limit * nearPercent
    ? BudgetLevel.near
    : BudgetLevel.ok;

class BudgetPot {
  const BudgetPot({
    required this.id,
    required this.name,
    required this.limitAtomic,
    required this.spentAtomic,
    required this.kind,
    required this.isCatchAll,
    required this.uncategorizedAtomic,
    required this.categories,
  });

  factory BudgetPot.fromJson(Map<String, dynamic> json) => BudgetPot(
    id: json['id'] as String,
    name: json['name'] as String,
    limitAtomic: json['limit_atomic'] as int,
    spentAtomic: json['spent_atomic'] as int,
    kind: PotKind.values.byName(json['kind'] as String),
    isCatchAll: json['is_catch_all'] as bool,
    uncategorizedAtomic: json['uncategorized_atomic'] as int,
    categories: [
      for (final row in json['categories'] as List)
        BudgetCategory.fromJson(row as Map<String, dynamic>),
    ],
  );

  final String id;
  final String name;
  final int limitAtomic;
  final int spentAtomic;
  final PotKind kind;
  final bool isCatchAll;
  final int uncategorizedAtomic;
  final List<BudgetCategory> categories;
}

class BudgetPlan {
  const BudgetPlan({
    required this.version,
    required this.limitAtomic,
    required this.spentAtomic,
    required this.daysLeft,
    required this.pots,
  });

  factory BudgetPlan.fromJson(Map<String, dynamic> json) => BudgetPlan(
    version: json['version'] as int,
    limitAtomic: json['monthly_limit_atomic'] as int,
    spentAtomic: json['spent_atomic'] as int,
    daysLeft: json['days_left'] as int,
    pots: [
      for (final row in json['pots'] as List)
        BudgetPot.fromJson(row as Map<String, dynamic>),
    ],
  );

  final int version;
  final int limitAtomic;
  final int spentAtomic;

  /// Days left to spend in, today included. Zero for any other month.
  final int daysLeft;
  final List<BudgetPot> pots;

  int get remainingAtomic => limitAtomic - spentAtomic;
}

class BudgetOverview {
  const BudgetOverview({
    required this.month,
    required this.currency,
    required this.minorUnit,
    required this.nearPercent,
    this.plan,
  });

  factory BudgetOverview.fromJson(Map<String, dynamic> json) => BudgetOverview(
    month: json['month'] as String,
    currency: json['currency'] as String,
    minorUnit: json['minor_unit'] as int,
    nearPercent: json['near_percent'] as int,
    plan: json['plan'] == null
        ? null
        : BudgetPlan.fromJson(json['plan'] as Map<String, dynamic>),
  );

  final String month;
  final String currency;
  final int minorUnit;
  final int nearPercent;
  final BudgetPlan? plan;

  Money money(int atomic) =>
      Money(atomic: atomic, currency: currency, minorUnit: minorUnit);

  BudgetLevel level(BudgetPot pot) => pot.kind == PotKind.goal
      ? BudgetLevel.ok
      : budgetLevel(pot.spentAtomic, pot.limitAtomic, nearPercent);
}

/// One pot as the editor sends it back.
class BudgetPotDraft {
  BudgetPotDraft({
    this.id,
    required this.name,
    required this.limitAtomic,
    this.kind = PotKind.daily,
    this.isCatchAll = false,
    Set<String>? categoryIds,
  }) : categoryIds = categoryIds ?? {};

  factory BudgetPotDraft.from(BudgetPot pot) => BudgetPotDraft(
    id: pot.id,
    name: pot.name,
    limitAtomic: pot.limitAtomic,
    kind: pot.kind,
    isCatchAll: pot.isCatchAll,
    categoryIds: {
      for (final category in pot.categories)
        if (category.assigned) category.id,
    },
  );

  final String? id;
  String name;
  int? limitAtomic;
  PotKind kind;
  final bool isCatchAll;
  final Set<String> categoryIds;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'limit_atomic': limitAtomic,
    'kind': kind.name,
    'is_catch_all': isCatchAll,
    'category_ids': categoryIds.toList(),
  };
}

class ReviewFinding {
  const ReviewFinding({
    required this.code,
    required this.title,
    required this.detail,
  });

  factory ReviewFinding.fromJson(Map<String, dynamic> json) => ReviewFinding(
    code: json['code'] as String,
    title: json['title'] as String,
    detail: json['detail'] as String,
  );

  final String code;
  final String title;
  final String detail;
}

class ReviewDay {
  const ReviewDay({
    required this.date,
    required this.label,
    required this.spentAtomic,
    required this.future,
  });

  factory ReviewDay.fromJson(Map<String, dynamic> json) => ReviewDay(
    date: DateTime.parse(json['date'] as String),
    label: json['label'] as String,
    spentAtomic: json['spent_atomic'] as int,
    future: json['future'] as bool,
  );

  final DateTime date;
  final String label;
  final int spentAtomic;
  final bool future;
}

class ReviewPot {
  const ReviewPot({
    required this.name,
    required this.kind,
    required this.spentAtomic,
    required this.shareAtomic,
    required this.previousAtomic,
    required this.monthSpentAtomic,
    required this.monthLimitAtomic,
    required this.status,
  });

  factory ReviewPot.fromJson(Map<String, dynamic> json) => ReviewPot(
    name: json['name'] as String,
    kind: PotKind.values.byName(json['kind'] as String),
    spentAtomic: json['spent_atomic'] as int,
    shareAtomic: json['share_atomic'] as int,
    previousAtomic: json['previous_spent_atomic'] as int,
    monthSpentAtomic: json['month_spent_atomic'] as int,
    monthLimitAtomic: json['month_limit_atomic'] as int,
    status: json['status'] as String,
  );

  final String name;
  final PotKind kind;
  final int spentAtomic;
  final int shareAtomic;
  final int previousAtomic;
  final int monthSpentAtomic;
  final int monthLimitAtomic;

  /// ok, fast, near, over, or reached for a goal.
  final String status;

  String get statusLabel => switch (status) {
    'over' => 'Batas habis',
    'near' => 'Hampir habis',
    'fast' => 'Terlalu cepat',
    'reached' => 'Tercapai',
    _ => kind == PotKind.goal ? 'Berjalan' : 'Aman',
  };

  bool get flagged => const {'over', 'near', 'fast'}.contains(status);
}

class ReviewTransaction {
  const ReviewTransaction({
    required this.date,
    required this.description,
    required this.potName,
    required this.amountAtomic,
  });

  factory ReviewTransaction.fromJson(Map<String, dynamic> json) =>
      ReviewTransaction(
        date: DateTime.parse(json['date'] as String),
        description: json['description'] as String,
        potName: json['pot_name'] as String,
        amountAtomic: json['amount_atomic'] as int,
      );

  final DateTime date;
  final String description;
  final String potName;
  final int amountAtomic;
}

class WeeklyReview {
  const WeeklyReview({
    required this.start,
    required this.end,
    required this.label,
    required this.complete,
    required this.hasNext,
    required this.currency,
    required this.minorUnit,
    required this.verdict,
    required this.headline,
    required this.spentAtomic,
    required this.shareAtomic,
    this.previousAtomic,
    this.averageAtomic,
    required this.month,
    required this.monthSpentAtomic,
    required this.monthLimitAtomic,
    required this.days,
    required this.pots,
    required this.topTransactions,
    required this.wentWell,
    required this.wentWrong,
    required this.watch,
    required this.otherCurrencies,
  });

  factory WeeklyReview.fromJson(Map<String, dynamic> json) {
    List<T> rows<T>(String key, T Function(Map<String, dynamic>) read) => [
      for (final row in json[key] as List) read(row as Map<String, dynamic>),
    ];
    return WeeklyReview(
      start: DateTime.parse(json['week_start'] as String),
      end: DateTime.parse(json['week_end'] as String),
      label: json['label'] as String,
      complete: json['complete'] as bool,
      hasNext: json['has_next'] as bool,
      currency: json['currency'] as String,
      minorUnit: json['minor_unit'] as int,
      verdict: json['verdict'] as String,
      headline: json['headline'] as String,
      spentAtomic: json['spent_atomic'] as int,
      shareAtomic: json['share_atomic'] as int,
      previousAtomic: json['previous_spent_atomic'] as int?,
      averageAtomic: json['average_spent_atomic'] as int?,
      month: json['month'] as String,
      monthSpentAtomic: json['month_spent_atomic'] as int,
      monthLimitAtomic: json['month_limit_atomic'] as int,
      days: rows('days', ReviewDay.fromJson),
      pots: rows('pots', ReviewPot.fromJson),
      topTransactions: rows('top_transactions', ReviewTransaction.fromJson),
      wentWell: rows('went_well', ReviewFinding.fromJson),
      wentWrong: rows('went_wrong', ReviewFinding.fromJson),
      watch: rows('watch', ReviewFinding.fromJson),
      otherCurrencies: rows(
        'other_currencies',
        (row) => Money(
          atomic: row['spent_atomic'] as int,
          currency: row['currency'] as String,
          minorUnit: row['minor_unit'] as int,
        ),
      ),
    );
  }

  final DateTime start;
  final DateTime end;
  final String label;
  final bool complete;
  final bool hasNext;
  final String currency;
  final int minorUnit;

  /// good, watch or over.
  final String verdict;
  final String headline;
  final int spentAtomic;
  final int shareAtomic;
  final int? previousAtomic;
  final int? averageAtomic;
  final String month;
  final int monthSpentAtomic;
  final int monthLimitAtomic;
  final List<ReviewDay> days;
  final List<ReviewPot> pots;
  final List<ReviewTransaction> topTransactions;
  final List<ReviewFinding> wentWell;
  final List<ReviewFinding> wentWrong;
  final List<ReviewFinding> watch;
  final List<Money> otherCurrencies;

  Money money(int atomic) =>
      Money(atomic: atomic, currency: currency, minorUnit: minorUnit);

  int get dailyShareAtomic => (shareAtomic / 7).round();
}

class BudgetRepository {
  const BudgetRepository(this.auth);
  final AuthRepository auth;

  bool get canWrite => const {
    'owner',
    'admin',
    'member',
  }.contains(auth.session?.household?.role);

  Future<BudgetOverview> overview({String? month}) async =>
      BudgetOverview.fromJson(
        await auth.budgetRequest('GET', month == null ? '' : '?month=$month')
            as Map<String, dynamic>,
      );

  Future<BudgetOverview> save({
    required int version,
    required int limitAtomic,
    required List<BudgetPotDraft> pots,
  }) async => BudgetOverview.fromJson(
    await auth.budgetRequest(
          'PUT',
          '',
          body: {
            'version': version,
            'monthly_limit_atomic': limitAtomic,
            'pots': [for (final pot in pots) pot.toJson()],
          },
        )
        as Map<String, dynamic>,
  );

  Future<WeeklyReview> week(DateTime day) async => WeeklyReview.fromJson(
    await auth.budgetRequest('GET', '/weeks/${isoDate(day)}')
        as Map<String, dynamic>,
  );
}
