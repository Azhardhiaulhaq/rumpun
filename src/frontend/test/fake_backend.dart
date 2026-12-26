import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rumpun_frontend/api/api_client.dart';
import 'package:rumpun_frontend/api/auth_repository.dart';
import 'package:rumpun_frontend/api/token_store.dart';

const signedInEmail = 'ratna@rumpun.app';
const signedInName = 'Ibu Ratna';
const generatedHouseholdName = 'Rumah Ibu Ratna';
const namedHousehold = 'Keluarga Santoso';

/// Stands in for the plugin so tests never touch a platform channel.
class FakeGoogle implements GoogleAuthenticator {
  FakeGoogle({this.idToken = 'google-id-token', this.error});

  final String? idToken;
  final Object? error;

  bool initialized = false;
  int authenticateCalls = 0;
  int signOutCalls = 0;

  @override
  Future<void> initialize(String serverClientId) async => initialized = true;

  @override
  Future<String?> authenticateAndGetIdToken() async {
    authenticateCalls++;
    if (error != null) throw error!;
    return idToken;
  }

  @override
  Future<void> signOut() async => signOutCalls++;
}

const candidateId = '88888888-8888-8888-8888-888888888888';
const bcaId = 'b0000000-0000-0000-0000-000000000001';
const jagoAzharId = 'b0000000-0000-0000-0000-000000000002';
const jagoLitaId = 'b0000000-0000-0000-0000-000000000003';
const inviteId = '33333333-3333-3333-3333-333333333333';
const invitingHousehold = 'Keluarga Budi';

Map<String, dynamic> _household({
  required bool isNamed,
  String role = 'owner',
}) => {
  'id': '22222222-2222-2222-2222-222222222222',
  'name': isNamed ? namedHousehold : generatedHouseholdName,
  'role': role,
  'base_currency': 'IDR',
  'is_named': isNamed,
};

Map<String, dynamic> _invite() => {
  'id': inviteId,
  'household_name': invitingHousehold,
  'role': 'member',
  'invited_by_name': 'Budi',
  'created_at': '2026-01-01T00:00:00Z',
};

Map<String, dynamic> tokenPayload({
  bool isNewUser = false,
  bool householdNamed = true,
  bool withHousehold = true,
  int invites = 0,
  String accessToken = 'access-token',
}) => {
  'access_token': accessToken,
  'refresh_token': 'refresh-token-that-is-long-enough-for-the-api',
  'token_type': 'bearer',
  'expires_in': 900,
  'user': {
    'id': '11111111-1111-1111-1111-111111111111',
    'email': signedInEmail,
    'display_name': signedInName,
  },
  'household': withHousehold ? _household(isNamed: householdNamed) : null,
  'is_new_user': isNewUser,
  'pending_invites': [for (var i = 0; i < invites; i++) _invite()],
};

/// `.../onboarding/invites/<id>/accept` -> `<id>`
String _inviteIdIn(String path) {
  final parts = path.split('/');
  return parts[parts.length - 2];
}

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _error(int status, String code, String message) => _json({
  'error': {'code': code, 'message': message, 'request_id': 'test'},
}, status);

/// Mirrors `src/backend/app/routers/auth.py` and `household.py` closely enough
/// that the UI exercises the same success and failure branches.
class FakeBackend {
  FakeBackend({
    this.isNewUser = false,
    this.householdNamed = true,
    this.withHousehold = true,
    this.invites = 0,
    this.failWithCode,
    this.failSetupWithCode,
    this.failInviteWithCode,
    this.members = const [],
    this.openInvites = const [],
    this.accounts = const [],
    this.recent = const [],
    this.candidates = const [],
    this.failDashboardWithCode,
    this.accountList = const [],
    this.transactionHistory = const [],
    this.laterTransactionHistory = const [],
    this.inboxAddress,
    this.gmailConnection,
    this.gmailSyncResult,
    this.failTransactionWithCode,
    this.trendBuckets = const [],
    this.trendChangeBps,
    this.trendSpendChangeBps,
  });

  final bool isNewUser;
  final bool householdNamed;
  final bool withHousehold;
  final int invites;
  final String? failWithCode;
  final String? failSetupWithCode;
  final String? failInviteWithCode;
  final List<Map<String, dynamic>> members;
  final List<Map<String, dynamic>> openInvites;
  final List<Map<String, dynamic>> accounts;
  final List<Map<String, dynamic>> recent;
  final List<Map<String, dynamic>> candidates;
  final String? failDashboardWithCode;
  final List<Map<String, dynamic>> accountList;
  final List<Map<String, dynamic>> transactionHistory;
  final List<Map<String, dynamic>> laterTransactionHistory;
  final Map<String, dynamic>? inboxAddress;
  final Map<String, dynamic>? gmailConnection;

  /// Overrides fields of the finished sync job the fake reports.
  final Map<String, dynamic>? gmailSyncResult;
  final String? failTransactionWithCode;
  final List<Map<String, dynamic>> trendBuckets;
  final int? trendChangeBps;
  final int? trendSpendChangeBps;

  /// Delay before every response, so tests can observe the in-flight state
  /// that an instant mock would skip past.
  Duration latency = Duration.zero;

  /// When true, every call carrying the current access token is rejected as
  /// expired until a refresh mints a new one. This is the ordinary state of an
  /// app left open longer than the access token's 15 minutes.
  bool accessTokenExpired = false;

  /// Set to reject the refresh itself, which is the only case that genuinely
  /// forces the household to sign in again.
  bool refreshTokenRejected = false;

  int refreshCalls = 0;
  int expiredCalls = 0;

  /// Bumped on every refresh so each round issues a distinguishable token, the
  /// way rotating tokens do on the real server.
  int _tokenGeneration = 0;

  String get currentAccessToken => 'access-token-$_tokenGeneration';

  Map<String, dynamic> _gmailSyncJob() => {
    'id': '99999999-9999-9999-9999-999999999999',
    'status': 'complete',
    'days': lastGmailSyncDays ?? 2,
    'discovered_count': 0,
    'candidate_count': 0,
    'unclassified_count': 0,
    'error_code': null,
    ...?gmailSyncResult,
  };

  Map<String, dynamic>? lastSetupBody;
  Map<String, dynamic>? lastInviteBody;
  int acceptCalls = 0;
  String? acceptedInviteId;
  String? declinedInviteId;
  String? revokedInviteId;
  Map<String, dynamic>? lastTransactionBody;
  Map<String, dynamic>? lastTransferBody;
  Map<String, dynamic>? lastAccountBody;
  Map<String, dynamic>? lastValuationBody;
  Map<String, dynamic>? lastCorrectionBody;
  Map<String, dynamic>? lastReversalBody;
  final List<Map<String, dynamic>> createdAccounts = [];
  final List<Map<String, dynamic>> createdBalances = [];
  final List<Map<String, dynamic>> recordedValuations = [];
  final List<Map<String, dynamic>> debtsList = [];
  Map<String, dynamic>? lastDebtPaymentBody;
  final List<Map<String, dynamic>> customCategories = [];

  /// What `GET /budget` and `GET /budget/weeks/{day}` answer.
  Map<String, dynamic> budget = {
    'month': '2026-12',
    'currency': 'IDR',
    'minor_unit': 0,
    'near_percent': 90,
    'plan': null,
  };
  Map<String, dynamic>? budgetWeek;
  Map<String, dynamic>? savedBudget;
  String? failBudgetWithCode;
  final List<String> requestedWeeks = [];
  String? lastTransactionsQueryAccountId;
  String? lastTransactionsQueryType;
  String? lastTransactionsQuerySearch;
  Map<String, dynamic>? lastBulkConfirmBody;
  Map<String, dynamic>? lastBulkActionBody;
  Map<String, dynamic>? lastBulkEditBody;
  String? deletedAccountId;
  String? deletedCategoryId;
  String? reassignedCategoryId;
  int transactionListCalls = 0;
  String? lastTrendCurrency;
  final List<String> transactionKeys = [];
  bool inboxAddressCreated = false;
  bool gmailDisconnected = false;
  int? lastGmailSyncDays;
  Map<String, dynamic>? lastCandidateEditBody;
  Map<String, dynamic>? _currentGmail;
  Map<String, dynamic>? _currentInbox;
  String? confirmedCandidateId;
  String? confirmIdempotencyKey;
  Map<String, dynamic>? lastConfirmBody;
  String? rejectedCandidateId;
  Map<String, dynamic>? lastTransactionUpdateBody;
  String? lastTransactionsQueryMonth;
  final List<Map<String, dynamic>> billsList = [];
  final List<Map<String, dynamic>> candidateRulesList = [];
  Map<String, dynamic> cashflowOverride = {
    'month': '2026-12',
    'currency': 'IDR',
    'minor_unit': 0,
    'income_atomic': 12000000,
    'expense_atomic': 4500000,
    'net_atomic': 7500000,
    'debt_paid_atomic': 0,
    'savings_rate_bps': 6250,
  };

  /// In-memory household lists, shaped like `src/backend/app/routers/lists.py`.
  final List<Map<String, dynamic>> lists = [];
  bool notifyOnAdd = true;
  int _listSeq = 0;
  final Map<String, Map<String, dynamic>> _itemsByClientId = {};

  Map<String, dynamic> _listJson(Map<String, dynamic> list) {
    final items = (list['items'] as List).cast<Map<String, dynamic>>();
    final open = items.where((i) => i['checked'] != true).toList();
    return {
      ...list,
      'item_count': items.length,
      'open_count': open.length,
      'preview': list['kind'] == 'note'
          ? ((list['body'] as String).isEmpty ? [] : [list['body']])
          : open.take(3).map((i) => i['text']).toList(),
      'updated_at': '2026-10-10T10:00:00Z',
    };
  }

  http.Response? _lists(String method, String path, String rawBody) {
    final parts = path.split('/lists').last.split('/')
      ..removeWhere((p) => p.isEmpty);
    final body = rawBody.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(rawBody) as Map<String, dynamic>;
    if (parts.isEmpty && method == 'GET') {
      return _json(lists.map(_listJson).toList(), 200);
    }
    if (parts.isEmpty && method == 'POST') {
      final list = <String, dynamic>{
        'id': 'list-${++_listSeq}',
        'name': (body['name'] as String).trim(),
        'kind': body['kind'],
        'icon': body['icon'] ?? 'basket',
        'tint': body['tint'] ?? 'sage',
        'version': 1,
        'body': '',
        'created_by': signedInName,
        'items': <Map<String, dynamic>>[],
      };
      lists.insert(0, list);
      return _json(_listJson(list), 201);
    }
    if (parts.first == 'preferences') {
      if (method == 'PATCH') notifyOnAdd = body['items_added'] as bool;
      return _json({'items_added': notifyOnAdd}, 200);
    }
    final list = lists.where((l) => l['id'] == parts.first).firstOrNull;
    if (list == null) return _error(404, 'list_not_found', 'List not found');
    final items = (list['items'] as List).cast<Map<String, dynamic>>();
    if (parts.length == 1) {
      if (method == 'DELETE') {
        lists.remove(list);
        return http.Response('', 204);
      }
      if (method == 'PATCH') {
        if (body['version'] != list['version']) {
          return _error(409, 'list_conflict', 'Conflict');
        }
        if (body['name'] != null) list['name'] = body['name'];
        if (body['body'] != null) list['body'] = body['body'];
        if (body['icon'] != null) list['icon'] = body['icon'];
        if (body['tint'] != null) list['tint'] = body['tint'];
        list['version'] = (list['version'] as int) + 1;
      }
      return _json(_listJson(list), 200);
    }
    if (parts[1] == 'clear-checked') {
      items.removeWhere((i) => i['checked'] == true);
      return _json(_listJson(list), 200);
    }
    if (parts[1] == 'items' && parts.length == 2) {
      final replay = _itemsByClientId[body['client_id']];
      if (replay != null) return _json(replay, 201);
      final item = <String, dynamic>{
        'id': 'item-${items.length + 1}-${list['id']}',
        'client_id': body['client_id'],
        'text': body['text'],
        'quantity': body['quantity'],
        'note': body['note'],
        'checked': false,
        'checked_by': null,
        'added_by': signedInName,
      };
      items.add(item);
      _itemsByClientId[body['client_id'] as String] = item;
      return _json(item, 201);
    }
    final item = items.where((i) => i['id'] == parts[2]).firstOrNull;
    if (item == null) return _error(404, 'list_item_not_found', 'Gone');
    if (method == 'DELETE') {
      items.remove(item);
      return http.Response('', 204);
    }
    for (final key in ['text', 'quantity', 'note']) {
      if (body.containsKey(key)) item[key] = body[key];
    }
    if (body['checked'] != null) {
      final wasChecked = item['checked'] == true;
      final checked = body['checked'] == true;
      final clientId = 'list-item-${item['id']}';
      if (list['kind'] == 'checklist' && checked != wasChecked) {
        if (checked) {
          item['stored_in'] = _storePurchase(item, clientId);
        } else {
          pantry.removeWhere((entry) => entry['client_id'] == clientId);
          _undoStockPurchase(clientId);
          item['stored_in'] = null;
        }
      }
      item['checked'] = body['checked'];
      item['checked_by'] = body['checked'] == true ? signedInName : null;
    }
    return _json(item, 200);
  }

  /// Household goods, shaped like `src/backend/app/routers/stock.py`.
  final List<Map<String, dynamic>> stock = [];
  final Map<String, (String, num)> _stockMoves = {};
  final List<Map<String, dynamic>> stockAdjustments = [];
  int _stockSeq = 0;

  /// Applies the next stock change, then loses the answer on the way back.
  bool dropNextStockAnswer = false;

  /// The server knows far more words; two are enough to test the routing.
  static final _goods = RegExp('sabun|sampo|odol|tisu|deterjen');

  Map<String, dynamic>? _stockNamed(String name) => stock
      .where((s) => s['name'].toLowerCase() == name.toLowerCase())
      .firstOrNull;

  Map<String, dynamic> addStock(
    String name, {
    num quantity = 1,
    num min = 0,
    String unit = 'pcs',
    String group = 'bath',
    String? note,
  }) {
    final item = <String, dynamic>{
      'id': 'goods-${++_stockSeq}',
      'client_id': 'seed-$_stockSeq',
      'name': name,
      'group': group,
      'quantity': quantity,
      'unit': unit,
      'min_quantity': min,
      'note': note,
      'added_by': signedInName,
    };
    stock.add(item);
    return item;
  }

  Map<String, dynamic> _restock(
    String name,
    num quantity,
    String clientId, {
    String unit = 'pcs',
    String group = 'other',
    String? itemId,
  }) {
    final match =
        stock.where((s) => s['id'] == itemId).firstOrNull ?? _stockNamed(name);
    final item =
        match ?? addStock(name, quantity: 0, unit: unit, group: group);
    item['quantity'] = (item['quantity'] as num) + quantity;
    _stockMoves[clientId] = (item['id'] as String, quantity);
    return item;
  }

  String _storePurchase(Map<String, dynamic> item, String clientId) {
    final name = item['text'] as String;
    final linked = item['stock_item_id'] as String?;
    if (linked != null ||
        _stockNamed(name) != null ||
        _goods.hasMatch(name.toLowerCase())) {
      final count = RegExp(r'^\d+').stringMatch(item['quantity'] ?? '') ?? '1';
      _restock(name, int.parse(count), clientId, itemId: linked);
      return 'stock';
    }
    if (!pantry.any((entry) => entry['client_id'] == clientId)) {
      pantry.add({
        'id': 'pantry-${++_pantrySeq}',
        'client_id': clientId,
        'name': name,
        'quantity': item['quantity'],
        'storage': 'fridge',
        'stored_on': pantryToday,
        'use_by': null,
        'note': item['note'],
        'added_by': signedInName,
        'created_at': '2026-10-30T10:00:00Z',
      });
    }
    return 'pantry';
  }

  void _undoStockPurchase(String clientId) {
    final move = _stockMoves.remove(clientId);
    final item = stock.where((s) => s['id'] == move?.$1).firstOrNull;
    if (move == null || item == null) return;
    item['quantity'] = (item['quantity'] as num) - move.$2;
    if (item['quantity'] == 0) stock.remove(item);
  }

  Map<String, dynamic> _stockItemJson(Map<String, dynamic> item) {
    Map<String, dynamic>? onList;
    for (final list in lists) {
      for (final row in (list['items'] as List).cast<Map<String, dynamic>>()) {
        if (row['checked'] != true &&
            (row['stock_item_id'] == item['id'] ||
                row['text'] == item['name'])) {
          onList = {'id': list['id'], 'name': list['name']};
        }
      }
    }
    return {...item, 'on_list': onList};
  }

  Map<String, dynamic> _stockJson() {
    int rank(Map<String, dynamic> i) => i['quantity'] <= 0
        ? 0
        : i['quantity'] <= i['min_quantity']
        ? 1
        : 2;
    final sorted = [...stock]
      ..sort((a, b) {
        final byStatus = rank(a).compareTo(rank(b));
        return byStatus != 0
            ? byStatus
            : (a['name'] as String).compareTo(b['name'] as String);
      });
    final target = lists.where((l) => l['kind'] == 'checklist').firstOrNull;
    return {
      'items': sorted.map(_stockItemJson).toList(),
      'shopping_list': target == null
          ? null
          : {'id': target['id'], 'name': target['name']},
    };
  }

  http.Response _stockRoute(String method, String path, String rawBody) {
    final parts = path.split('/stock').last.split('/')
      ..removeWhere((p) => p.isEmpty);
    final body = rawBody.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(rawBody) as Map<String, dynamic>;
    if (parts.isEmpty && method == 'GET') return _json(_stockJson(), 200);
    if (parts.isEmpty) {
      final replay = stock
          .where((s) => s['client_id'] == body['client_id'])
          .firstOrNull;
      if (replay != null) return _json(_stockItemJson(replay), 201);
      if (_stockNamed(body['name'] as String) != null) {
        return _error(409, 'stock_name_taken', '${body['name']} sudah ada.');
      }
      final item = addStock(
        body['name'] as String,
        quantity: body['quantity'] as num,
        min: body['min_quantity'] as num,
        unit: body['unit'] as String,
        group: body['group'] as String? ?? 'other',
        note: body['note'] as String?,
      )..['client_id'] = body['client_id'];
      return _json(_stockItemJson(item), 201);
    }
    if (parts.first == 'to-list') {
      final ids = (body['item_ids'] as List?)?.cast<String>();
      final chosen = stock
          .where(
            (s) =>
                _stockItemJson(s)['on_list'] == null &&
                (ids?.contains(s['id']) ??
                    (s['quantity'] as num) <= (s['min_quantity'] as num)),
          )
          .toList();
      var target = lists.where((l) => l['kind'] == 'checklist').firstOrNull;
      if (target == null && chosen.isNotEmpty) {
        target = <String, dynamic>{
          'id': 'list-${++_listSeq}',
          'name': 'Belanja rumah',
          'kind': 'checklist',
          'version': 1,
          'body': '',
          'created_by': signedInName,
          'items': <Map<String, dynamic>>[],
        };
        lists.insert(0, target);
      }
      for (final item in chosen) {
        (target!['items'] as List).add(<String, dynamic>{
          'id': 'row-${item['id']}',
          'client_id': 'row-${item['id']}',
          'text': item['name'],
          'quantity': null,
          'note': null,
          'checked': false,
          'checked_by': null,
          'added_by': signedInName,
          'stock_item_id': item['id'],
        });
      }
      return _json({
        'list': target == null
            ? null
            : {'id': target['id'], 'name': target['name']},
        'added': [for (final item in chosen) item['name']],
        ..._stockJson(),
      }, 200);
    }
    if (parts.first == 'from-pantry') {
      final source = pantry
          .where((p) => p['id'] == body['pantry_item_id'])
          .firstOrNull;
      if (source == null) return _error(404, 'pantry_item_not_found', 'Gone');
      pantry.remove(source);
      final item = _restock(
        source['name'] as String,
        1,
        source['client_id'] as String,
      );
      return _json(_stockItemJson(item), 201);
    }
    final item = stock.where((s) => s['id'] == parts.first).firstOrNull;
    if (item == null) {
      return _error(404, 'stock_item_not_found', 'Barang ini sudah dihapus.');
    }
    if (method == 'DELETE') {
      stock.remove(item);
      return http.Response('', 204);
    }
    if (parts.length > 1) {
      stockAdjustments.add({...body, 'item': item['name']});
      final key = body['client_id'] as String;
      if (!_stockMoves.containsKey(key)) {
        final before = item['quantity'] as num;
        final after = before + (body['delta'] as num);
        item['quantity'] = after < 0 ? 0 : after;
        _stockMoves[key] = (item['id'] as String, body['delta'] as num);
      }
      if (dropNextStockAnswer) {
        dropNextStockAnswer = false;
        throw const SocketException('Connection reset');
      }
      return _json(_stockItemJson(item), 200);
    }
    if (body.containsKey('quantity') &&
        item['quantity'] != body['expected_quantity']) {
      return _error(409, 'stock_conflict', 'Jumlahnya baru saja diubah.');
    }
    for (final key in ['name', 'group', 'quantity', 'unit', 'note']) {
      if (body.containsKey(key)) item[key] = body[key];
    }
    if (body.containsKey('min_quantity')) {
      item['min_quantity'] = body['min_quantity'];
    }
    return _json(_stockItemJson(item), 200);
  }

  /// What reading a receipt answers; a (status, code, message) tuple fails.
  Object receiptReply = const (503, 'receipt_parser_unavailable', 'Off');
  Map<String, dynamic>? lastReceiptPhotos;
  final List<Map<String, dynamic>> receiptSaves = [];
  final Map<String, Map<String, dynamic>> _receipts = {};

  /// Saves the next receipt, then loses the answer on the way back.
  bool dropNextReceiptAnswer = false;

  http.Response _groceryReceiptRoute(String path, String rawBody) {
    final body = jsonDecode(rawBody) as Map<String, dynamic>;
    if (path.endsWith('/parse')) {
      lastReceiptPhotos = body;
      return switch (receiptReply) {
        (final int status, final String code, final String message) => _error(
          status,
          code,
          message,
        ),
        final reply => _json(reply, 200),
      };
    }
    receiptSaves.add(body);
    final key = body['client_id'] as String;
    final replay = _receipts[key];
    if (replay != null) {
      return jsonEncode(replay['request']) == rawBody
          ? _json(replay['answer'] as Object, 201)
          : _error(409, 'receipt_already_saved', 'Sudah tersimpan.');
    }
    final items = (body['items'] as List).cast<Map<String, dynamic>>();
    final changed = <Map<String, dynamic>>[];
    for (final (index, line) in items.indexed) {
      if (line['destination'] == 'stock') {
        final item = _restock(
          line['name'] as String,
          line['quantity'] as num,
          'receipt-$key-$index',
          unit: line['unit'] as String,
          group: line['group'] as String? ?? 'other',
          itemId: line['stock_item_id'] as String?,
        );
        changed.add({
          'id': item['id'],
          'name': item['name'],
          'added': line['quantity'],
          'quantity': item['quantity'],
          'unit': item['unit'],
        });
      } else {
        pantry.add({
          'id': 'pantry-${++_pantrySeq}',
          'client_id': 'receipt-$key-$index',
          'name': line['name'],
          'quantity': line['quantity'] == null
              ? null
              : '${line['quantity']} ${line['unit']}',
          'storage': line['destination'],
          'stored_on': body['purchased_on'] ?? pantryToday,
          'use_by': null,
          'note': null,
          'added_by': signedInName,
          'created_at': '2026-10-30T10:00:00Z',
        });
      }
    }
    final answer = {
      'id': 'receipt-$key',
      'pantry_count': items.length - changed.length,
      'stock_count': changed.length,
      'stock': changed,
    };
    _receipts[key] = {'request': body, 'answer': answer};
    if (dropNextReceiptAnswer) {
      dropNextReceiptAnswer = false;
      throw const SocketException('Connection reset');
    }
    return _json(answer, 201);
  }

  /// In-memory pantry, shaped like the backend's `/pantry` routes.
  final List<Map<String, dynamic>> pantry = [];
  int _pantrySeq = 0;
  Map<String, dynamic>? lastIdeasBody;
  List<String>? lastConsumed;
  Map<String, dynamic>? latestSuggestion;

  /// What POST /pantry/ideas answers with; null answers 503 like a server
  /// with no recipe model configured.
  Map<String, dynamic>? Function(Map<String, dynamic> body)? ideasReply;

  /// "Today" for items stored without an explicit date.
  String pantryToday = '2026-10-30';

  http.Response? _pantryRoute(String method, String path, String rawBody) {
    final parts = path.split('/pantry').last.split('/')
      ..removeWhere((p) => p.isEmpty);
    final body = rawBody.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(rawBody) as Map<String, dynamic>;
    List<Map<String, dynamic>> sorted() => [...pantry]
      ..sort((a, b) => (a['stored_on'] as String).compareTo(b['stored_on']));
    if (parts.isEmpty && method == 'GET') {
      return _json({'items': sorted()}, 200);
    }
    if (parts.isEmpty && method == 'POST') {
      final replay = pantry
          .where((p) => p['client_id'] == body['client_id'])
          .firstOrNull;
      if (replay != null) return _json(replay, 201);
      if (pantry.length >= 500) {
        return _error(422, 'pantry_limit', 'Too many items');
      }
      final item = <String, dynamic>{
        'id': 'pantry-${++_pantrySeq}',
        'client_id': body['client_id'],
        'name': (body['name'] as String).trim(),
        'quantity': body['quantity'],
        'storage': body['storage'] ?? 'fridge',
        'stored_on': body['stored_on'] ?? pantryToday,
        'use_by': body['use_by'],
        'note': body['note'],
        'added_by': signedInName,
        'created_at': '2026-10-10T10:00:00Z',
      };
      pantry.add(item);
      return _json(item, 201);
    }
    if (parts.first == 'consume') {
      final ids = (body['item_ids'] as List).cast<String>();
      lastConsumed = ids;
      pantry.removeWhere((p) => ids.contains(p['id']));
      return _json({'items': sorted()}, 200);
    }
    if (parts.first == 'ideas') {
      if (parts.length > 1 && parts[1] == 'latest') {
        return _json({'suggestion': latestSuggestion}, 200);
      }
      if (pantry.isEmpty) return _error(422, 'pantry_empty', 'Empty');
      lastIdeasBody = body;
      final reply = ideasReply?.call(body);
      if (reply == null) {
        return _error(503, 'recipe_service_unavailable', 'Not configured');
      }
      latestSuggestion = reply;
      return _json(reply, 201);
    }
    final item = pantry.where((p) => p['id'] == parts.first).firstOrNull;
    if (item == null) {
      return _error(404, 'pantry_item_not_found', 'Gone');
    }
    if (method == 'DELETE') {
      pantry.remove(item);
      return http.Response('', 204);
    }
    for (final key in [
      'name',
      'quantity',
      'storage',
      'stored_on',
      'use_by',
      'note',
    ]) {
      if (body.containsKey(key)) item[key] = body[key];
    }
    return _json(item, 200);
  }

  /// When true every request fails the way a lost connection does, before any
  /// response exists to inspect.
  bool offline = false;

  http.Client build() => MockClient((request) async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    if (offline) {
      throw const SocketException('No route to host');
    }
    final path = request.url.path;
    final method = request.method;

    if (path.endsWith('/auth/refresh')) {
      refreshCalls++;
      if (refreshTokenRejected) {
        return _error(401, 'invalid_refresh_token', 'Refresh ditolak.');
      }
      // A completed refresh is what makes the old access token stale, so
      // the expiry clears itself here rather than by a test flag.
      _tokenGeneration++;
      accessTokenExpired = false;
      return _json(
        tokenPayload(
          isNewUser: isNewUser,
          householdNamed: householdNamed,
          withHousehold: withHousehold,
          invites: invites,
          accessToken: currentAccessToken,
        ),
        200,
      );
    }

    // Mirrors the real dependency: the token is checked before the route
    // runs, so an expired one fails whatever it was asking for.
    if (accessTokenExpired &&
        request.headers['Authorization'] != null &&
        !path.endsWith('/auth/logout')) {
      expiredCalls++;
      return _error(401, 'invalid_token', 'Token kedaluwarsa.');
    }

    if (path.contains('/api/v1/lists')) {
      final response = _lists(method, path, request.body);
      if (response != null) return response;
    }

    if (path.contains('/api/v1/stock')) {
      return _stockRoute(method, path, request.body);
    }

    if (path.contains('/api/v1/receipts/groceries')) {
      return _groceryReceiptRoute(path, request.body);
    }

    if (path.contains('/api/v1/pantry')) {
      final response = _pantryRoute(method, path, request.body);
      if (response != null) return response;
    }

    if (path.endsWith('/onboarding/household') && method == 'POST') {
      if (failSetupWithCode != null) {
        return _error(422, failSetupWithCode!, 'Ditolak oleh server uji.');
      }
      lastSetupBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'id': '22222222-2222-2222-2222-222222222222',
        'name': (lastSetupBody!['name'] as String).trim(),
        'role': 'owner',
        'base_currency': lastSetupBody!['base_currency'],
        'is_named': true,
      }, 201);
    }

    if (path.contains('/onboarding/invites/') && path.endsWith('/accept')) {
      if (failSetupWithCode != null) {
        return _error(409, failSetupWithCode!, 'Ditolak oleh server uji.');
      }
      acceptCalls++;
      acceptedInviteId = _inviteIdIn(path);
      return _json({
        'id': '44444444-4444-4444-4444-444444444444',
        'name': invitingHousehold,
        'role': 'member',
        'base_currency': 'IDR',
        'is_named': true,
      }, 200);
    }

    if (path.contains('/onboarding/invites/') && path.endsWith('/decline')) {
      declinedInviteId = _inviteIdIn(path);
      return http.Response('', 204);
    }

    if (path.endsWith('/household/people') && method == 'GET') {
      return _json({'members': members, 'invites': openInvites}, 200);
    }

    if (path.endsWith('/household/invites') && method == 'POST') {
      if (failInviteWithCode != null) {
        return _error(409, failInviteWithCode!, 'Ditolak oleh server uji.');
      }
      lastInviteBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'id': inviteId,
        'email': lastInviteBody!['email'],
        'role': lastInviteBody!['role'],
        'state': 'pending',
        'created_at': '2026-01-01T00:00:00Z',
      }, 201);
    }

    if (path.contains('/household/invites/') && method == 'DELETE') {
      revokedInviteId = path.split('/').last;
      return http.Response('', 204);
    }

    if (path.endsWith('/household') && method == 'PATCH') {
      if (failSetupWithCode != null) {
        return _error(422, failSetupWithCode!, 'Ditolak oleh server uji.');
      }
      lastSetupBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'id': '22222222-2222-2222-2222-222222222222',
        'name': (lastSetupBody!['name'] as String).trim(),
        'role': 'owner',
        'base_currency': lastSetupBody!['base_currency'],
        'is_named': true,
      }, 200);
    }

    if (path.endsWith('/accounts') && method == 'GET') {
      return _json([...accountList, ...createdAccounts], 200);
    }

    if (path.contains('/accounts/') &&
        !path.endsWith('/correct') &&
        !path.endsWith('/valuations') &&
        method == 'PATCH') {
      final accountId = path.split('/').last;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final all = [...accountList, ...createdAccounts];
      final target = all.firstWhere(
        (a) => a['id'] == accountId,
        orElse: () => {
          'id': accountId,
          'name': body['name'] ?? 'Akun',
          'kind': 'bank',
          'currency': 'IDR',
          'visibility': 'household',
          'minor_unit': 0,
        },
      );
      if (body['name'] != null) target['name'] = body['name'];
      if (body['status'] != null) target['status'] = body['status'];
      if (body['is_pinned'] != null) target['is_pinned'] = body['is_pinned'];
      if (body['clear_owner_label'] == true) {
        target['owner_label'] = null;
      } else if (body.containsKey('owner_label')) {
        target['owner_label'] = body['owner_label'];
      }
      return _json(target, 200);
    }

    if (path.contains('/accounts/') && method == 'DELETE') {
      final accountId = path.split('/').last;
      deletedAccountId = accountId;
      return _json({'account_id': accountId, 'action': 'deleted'}, 200);
    }

    if (path.endsWith('/accounts') && method == 'POST') {
      lastAccountBody = jsonDecode(request.body) as Map<String, dynamic>;
      final currency = lastAccountBody!['currency'] as String;
      final id =
          'aaaaaaaa-aaaa-aaaa-aaaa-${createdAccounts.length.toString().padLeft(12, '0')}';
      final created = {
        'id': id,
        ...lastAccountBody!,
        'minor_unit':
            lastAccountBody!['minor_unit'] ??
            (const ['IDR', 'JPY', 'KRW'].contains(currency) ? 0 : 2),
        'visibility': 'household',
      };
      createdAccounts.add(created);
      createdBalances.add({
        'account_id': id,
        'name': created['name'],
        'kind': created['kind'],
        'currency': currency,
        'minor_unit': created['minor_unit'],
        'balance_atomic': 0,
      });
      return _json(created, 201);
    }

    if (path.endsWith('/budget') || path.contains('/budget/weeks/')) {
      if (failBudgetWithCode case final code?) {
        return _error(code == 'budget_changed' ? 409 : 500, code, code);
      }
      if (method == 'PUT') {
        savedBudget = jsonDecode(request.body) as Map<String, dynamic>;
        return _json(budget, 200);
      }
      if (path.endsWith('/budget')) return _json(budget, 200);
      requestedWeeks.add(path.split('/').last);
      return _json(budgetWeek!, 200);
    }
    if (path.endsWith('/categories') &&
        !path.endsWith('/dashboard/categories') &&
        method == 'GET') {
      return _json([
        {
          'id': 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',
          'name': 'General expense',
          'category_type': 'expense',
          'budget_atomic': null,
          'transaction_count': 0,
        },
        {
          'id': 'ffffffff-ffff-ffff-ffff-ffffffffffff',
          'name': 'General income',
          'category_type': 'income',
          'budget_atomic': null,
          'transaction_count': 0,
        },
        ...customCategories,
      ], 200);
    }
    if (path.endsWith('/dashboard/categories') && method == 'GET') {
      final month = request.url.queryParameters['month'] ?? '2026-12';
      return _json({
        'month': month,
        'currency': 'IDR',
        'minor_unit': 0,
        'items': [],
      }, 200);
    }
    if (path.endsWith('/dashboard/cashflow') && method == 'GET') {
      final month = request.url.queryParameters['month'] ?? '2026-12';
      return _json({...cashflowOverride, 'month': month}, 200);
    }
    if (path.endsWith('/candidates/rules') && method == 'GET') {
      return _json(candidateRulesList, 200);
    }
    if (path.contains('/candidates/rules/') && method == 'DELETE') {
      final id = path.split('/').last;
      candidateRulesList.removeWhere((r) => r['id'] == id);
      return http.Response('', 204);
    }
    if (path.endsWith('/bills') && method == 'GET') {
      final month = request.url.queryParameters['month'] ?? '2026-12';
      var totalDue = 0;
      var totalPaid = 0;
      var remaining = 0;
      var unpaidCount = 0;
      for (final b in billsList) {
        final amt = b['amount_atomic'] as int? ?? 0;
        totalDue += amt;
        if (b['is_paid'] == true) {
          totalPaid += amt;
        } else {
          remaining += amt;
          unpaidCount++;
        }
      }
      return _json({
        'month': month,
        'currency': 'IDR',
        'minor_unit': 0,
        'total_due_atomic': totalDue,
        'total_paid_atomic': totalPaid,
        'remaining_atomic': remaining,
        'unpaid_count': unpaidCount,
        'items': billsList,
      }, 200);
    }
    if (path.endsWith('/bills') && method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final created = <String, dynamic>{
        'id': 'bill-${billsList.length + 1}',
        'name': body['name'],
        'amount_atomic': body['amount_atomic'],
        'currency': body['currency'] ?? 'IDR',
        'minor_unit': 0,
        'due_day': body['due_day'],
        'due_date': '2026-12-${body['due_day'].toString().padLeft(2, '0')}',
        'days_until_due': 2,
        'is_overdue': false,
        'is_paid': false,
        'period_month': '2026-12',
        'account_id': body['account_id'],
        'category_id': body['category_id'],
        'debt_id': body['debt_id'],
        'remind_days_before': body['remind_days_before'] ?? 2,
        'is_active': true,
        'note': body['note'],
      };
      billsList.add(created);
      return _json(created, 201);
    }
    if (path.contains('/bills/') && path.endsWith('/pay') && method == 'POST') {
      final parts = path.split('/');
      final billId = parts[parts.length - 2];
      final bill = billsList.firstWhere((b) => b['id'] == billId);
      bill['is_paid'] = true;
      bill['paid_at'] = DateTime.now().toUtc().toIso8601String();
      bill['paid_amount_atomic'] = bill['amount_atomic'];
      return _json(bill, 200);
    }
    if (path.contains('/bills/') &&
        path.endsWith('/pay') &&
        method == 'DELETE') {
      final parts = path.split('/');
      final billId = parts[parts.length - 2];
      final bill = billsList.firstWhere((b) => b['id'] == billId);
      bill['is_paid'] = false;
      bill['paid_at'] = null;
      bill['paid_amount_atomic'] = null;
      return _json(bill, 200);
    }
    if (path.contains('/bills/') && method == 'DELETE') {
      final billId = path.split('/').last;
      billsList.removeWhere((b) => b['id'] == billId);
      return http.Response('', 204);
    }
    if (path.endsWith('/receipts/parse') && method == 'POST') {
      return _json({
        'amount_atomic': 45000,
        'currency': 'IDR',
        'description': 'Kopi Kenangan',
        'transaction_type': 'expense',
        'confidence': 'high',
        'notes': 'QRIS BCA',
      }, 200);
    }
    if (path.endsWith('/categories') && method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final created = {
        'id': 'cat-${customCategories.length + 1}',
        ...body,
        'transaction_count': 0,
      };
      customCategories.add(created);
      return _json(created, 201);
    }
    if (path.contains('/categories/') &&
        path.endsWith('/budget') &&
        method == 'PATCH') {
      return _json({
        'id': 'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',
        'name': 'General expense',
        'category_type': 'expense',
        ...jsonDecode(request.body) as Map<String, dynamic>,
      }, 200);
    }
    if (path.contains('/categories/') && method == 'PATCH') {
      final id = path.split('/').last;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'id': id,
        'name': body['name'] ?? 'Kategori',
        'category_type': 'expense',
        'budget_atomic': body['budget_atomic'],
        'transaction_count': 0,
      }, 200);
    }
    if (path.contains('/categories/') && method == 'DELETE') {
      final id = path.split('/').last;
      deletedCategoryId = id;
      reassignedCategoryId = request.url.queryParameters['reassign_to'];
      customCategories.removeWhere((c) => c['id'] == id);
      return _json({
        'category_id': id,
        'reassigned_to': reassignedCategoryId,
        'reassigned_count': reassignedCategoryId == null ? 0 : 1,
      }, 200);
    }
    if (path.endsWith('/transactions/export') && method == 'GET') {
      return http.Response(
        'Tanggal,Jenis,Keterangan,Akun,Akun Tujuan,Kategori,Nominal,Mata Uang\n',
        200,
        headers: {'content-type': 'text/csv; charset=utf-8'},
      );
    }
    if (path.contains('/transactions/') &&
        !path.endsWith('/reverse') &&
        method == 'PATCH') {
      final txId = path.split('/').last;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      lastTransactionUpdateBody = body;
      final tx = transactionHistory.firstWhere(
        (t) => t['id'] == txId,
        orElse: () => transactionHistory.first,
      );
      if (body['description'] != null) tx['description'] = body['description'];
      if (body['amount_atomic'] != null) {
        tx['amount_atomic'] = body['amount_atomic'];
      }
      if (body['category_id'] != null) tx['category_id'] = body['category_id'];
      if (body['account_id'] != null) tx['account_id'] = body['account_id'];
      return _json(tx, 200);
    }
    if (path.endsWith('/transactions') && method == 'GET') {
      transactionListCalls++;
      lastTransactionsQueryAccountId =
          request.url.queryParameters['account_id'];
      lastTransactionsQueryType =
          request.url.queryParameters['transaction_type'];
      lastTransactionsQuerySearch = request.url.queryParameters['q'];
      lastTransactionsQueryMonth = request.url.queryParameters['month'];
      final source = request.url.queryParameters.containsKey('cursor')
          ? laterTransactionHistory
          : transactionHistory;
      var filtered = [...source];
      if (lastTransactionsQueryAccountId != null) {
        filtered = filtered
            .where(
              (t) =>
                  t['account_id'] == lastTransactionsQueryAccountId ||
                  t['destination_account_id'] == lastTransactionsQueryAccountId,
            )
            .toList();
      }
      if (lastTransactionsQuerySearch != null &&
          lastTransactionsQuerySearch!.isNotEmpty) {
        final q = lastTransactionsQuerySearch!.toLowerCase();
        filtered = filtered
            .where(
              (t) => (t['description'] as String).toLowerCase().contains(q),
            )
            .toList();
      }
      var sumIn = 0;
      var sumOut = 0;
      for (final t in filtered) {
        final amt = t['amount_atomic'] as int? ?? 0;
        if (t['direction'] == 'out') {
          sumOut += amt;
        } else {
          sumIn += amt;
        }
      }
      return _json({
        'items': filtered,
        'next_cursor':
            request.url.queryParameters.containsKey('cursor') ||
                laterTransactionHistory.isEmpty ||
                lastTransactionsQueryAccountId != null
            ? null
            : 'older-page',
        'summary': {
          'income_by_currency': {'IDR': sumIn},
          'expense_by_currency': {'IDR': sumOut},
          'net_by_currency': {'IDR': sumIn - sumOut},
          'total_count': filtered.length,
        },
      }, 200);
    }

    if (path.endsWith('/debts') && method == 'GET') {
      final payable = <String, int>{};
      final receivable = <String, int>{};
      for (final d in debtsList) {
        if (d['status'] != 'active') continue;
        final cur = d['currency'] as String? ?? 'IDR';
        final rem = d['remaining_atomic'] as int? ?? 0;
        if (d['direction'] == 'payable') {
          payable[cur] = (payable[cur] ?? 0) + rem;
        } else {
          receivable[cur] = (receivable[cur] ?? 0) + rem;
        }
      }
      return _json({
        'items': debtsList,
        'payable_by_currency': payable,
        'receivable_by_currency': receivable,
      }, 200);
    }
    if (path.endsWith('/debts') && method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final created = {
        'id': 'debt-${debtsList.length + 1}',
        'name': body['name'],
        'counterparty': body['counterparty'],
        'direction': body['direction'] ?? 'payable',
        'principal_atomic': body['principal_atomic'],
        'paid_atomic': 0,
        'remaining_atomic': body['principal_atomic'],
        'currency': body['currency'] ?? 'IDR',
        'minor_unit': body['minor_unit'] ?? 0,
        'started_at':
            body['started_at'] ?? DateTime.now().toUtc().toIso8601String(),
        'due_at': body['due_at'],
        'note': body['note'],
        'status': 'active',
        'payment_count': 0,
        'payments': <Map<String, dynamic>>[],
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      debtsList.add(created);
      return _json(created, 201);
    }
    if (path.contains('/debts/') &&
        path.endsWith('/payments') &&
        method == 'POST') {
      final parts = path.split('/');
      final debtId = parts[parts.length - 2];
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final debt = debtsList.firstWhere((d) => d['id'] == debtId);
      lastDebtPaymentBody = body;
      final amt = body['amount_atomic'] as int? ?? 1000000;
      final payments = (debt['payments'] as List).cast<Map<String, dynamic>>();
      payments.add({
        'id': 'pay-${payments.length + 1}',
        'debt_id': debtId,
        'amount_atomic': amt,
        'currency': debt['currency'],
        'minor_unit': debt['minor_unit'],
        'occurred_at':
            body['occurred_at'] ?? DateTime.now().toUtc().toIso8601String(),
        'note': body['note'],
        'ledger_transaction_id': body['ledger_transaction_id'],
        'account_name': body['account_id'] == null ? null : 'Jago (Azhar)',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      debt['paid_atomic'] = (debt['paid_atomic'] as int) + amt;
      final rem =
          (debt['principal_atomic'] as int) - (debt['paid_atomic'] as int);
      debt['remaining_atomic'] = rem < 0 ? 0 : rem;
      debt['payment_count'] = payments.length;
      if (debt['remaining_atomic'] == 0) debt['status'] = 'settled';
      return _json(debt, 201);
    }
    if (path.contains('/debts/') && method == 'GET') {
      final debtId = path.split('/').last;
      final debt = debtsList.firstWhere((d) => d['id'] == debtId);
      return _json(debt, 200);
    }
    if (path.contains('/debts/') && method == 'DELETE') {
      final debtId = path.split('/').last;
      debtsList.removeWhere((d) => d['id'] == debtId);
      return http.Response('', 204);
    }

    if (path.contains('/accounts/') &&
        path.endsWith('/correct') &&
        method == 'POST') {
      lastCorrectionBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        'id': 'dddddddd-dddd-dddd-dddd-dddddddddddd',
        'transaction_type': 'adjustment',
        'status': 'posted',
        'description': 'Koreksi saldo',
        'occurred_at': DateTime.now().toUtc().toIso8601String(),
        'amount_atomic': 1,
        'currency': 'IDR',
        'direction': 'in',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      }, 201);
    }
    if (path.contains('/accounts/') &&
        path.endsWith('/valuations') &&
        method == 'GET') {
      final accountId = path.split('/')[path.split('/').length - 2];
      return _json([
        for (final value in recordedValuations)
          if (value['account_id'] == accountId) value,
      ], 200);
    }

    if (path.contains('/accounts/') &&
        path.endsWith('/valuations') &&
        method == 'POST') {
      lastValuationBody = jsonDecode(request.body) as Map<String, dynamic>;
      final accountId = path.split('/')[path.split('/').length - 2];
      final account = [
        ...accountList,
        ...createdAccounts,
      ].firstWhere((a) => a['id'] == accountId);
      final value = {
        'id': 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        'account_id': accountId,
        'value_atomic': lastValuationBody!['value_atomic'],
        'currency': account['currency'],
        'minor_unit': account['minor_unit'],
        'quantity': lastValuationBody!['quantity'],
        'unit': account['unit'],
        'effective_at':
            lastValuationBody!['effective_at'] ??
            DateTime.now().toUtc().toIso8601String(),
        'source': 'manual',
      };
      recordedValuations.add(value);
      final balance = createdBalances
          .where((a) => a['account_id'] == accountId)
          .firstOrNull;
      if (balance != null) {
        balance['balance_atomic'] = value['value_atomic'];
        balance['quantity'] = value['quantity'];
        balance['unit'] = value['unit'];
        balance['valued_at'] = value['effective_at'];
      }
      return _json(value, 201);
    }

    if (path.contains('/transactions/') &&
        path.endsWith('/reverse') &&
        method == 'POST') {
      lastReversalBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        ...transactionHistory.first,
        'id': 'cccccccc-cccc-cccc-cccc-cccccccccccc',
        'transaction_type': 'reversal',
        'reverses_transaction_id': transactionHistory.first['id'],
      }, 201);
    }

    if (path.endsWith('/transactions') && method == 'POST') {
      // Recorded before the failure branch, so a test can assert that a
      // retry reused the key rather than minting a new one.
      transactionKeys.add(request.headers['Idempotency-Key'] ?? '');
      if (failTransactionWithCode != null) {
        return _error(422, failTransactionWithCode!, 'Rejected');
      }
      lastTransactionBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({'id': '99999999-9999-9999-9999-999999999999'}, 201);
    }

    if (path.endsWith('/transfers') && method == 'POST') {
      if (failTransactionWithCode != null) {
        return _error(422, failTransactionWithCode!, 'Rejected');
      }
      lastTransferBody = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({'id': '99999999-9999-9999-9999-999999999999'}, 201);
    }

    if (path.endsWith('/inbox/address') && method == 'GET') {
      // The API answers null when no address exists yet, which is a
      // valid JSON body and not an error.
      final body = _currentInbox ?? inboxAddress;
      if (body == null) return http.Response('null', 200);
      return _json(body, 200);
    }

    if (path.endsWith('/inbox/address') && method == 'POST') {
      inboxAddressCreated = true;
      // Held so the reload after creating returns the new address, the
      // way the real API would.
      _currentInbox = inboxAddress ?? inboxAddressJson();
      return _json(_currentInbox!, 201);
    }

    if (path.endsWith('/gmail/connection') && method == 'GET') {
      final body = gmailDisconnected
          ? null
          : (_currentGmail ?? gmailConnection);
      return body == null ? http.Response('null', 200) : _json(body, 200);
    }

    if (path.endsWith('/gmail/sync') && method == 'POST') {
      lastGmailSyncDays =
          (jsonDecode(request.body) as Map<String, dynamic>)['days'] as int;
      return _json(_gmailSyncJob(), 200);
    }

    if (path.contains('/gmail/sync/') && method == 'GET') {
      return _json(_gmailSyncJob(), 200);
    }

    if (path.endsWith('/gmail/connect') && method == 'POST') {
      return _json({
        'authorization_url': 'https://accounts.google.com/o/oauth2/v2/auth',
      }, 200);
    }

    if (path.endsWith('/gmail/connection') && method == 'DELETE') {
      gmailDisconnected = true;
      _currentGmail = null;
      return http.Response('', 204);
    }

    if (failWithCode != null) {
      return _error(401, failWithCode!, 'Ditolak oleh server uji.');
    }
    if (path.endsWith('/dashboard/trends') && method == 'GET') {
      if (failDashboardWithCode != null) {
        return _error(503, failDashboardWithCode!, 'Trends failed');
      }
      lastTrendCurrency = request.url.queryParameters['currency'];
      return _json({
        'currency': lastTrendCurrency ?? 'IDR',
        'granularity': 'week',
        'buckets': trendBuckets,
        'change_bps': trendChangeBps,
        'spend_change_bps': trendSpendChangeBps,
      }, 200);
    }

    if (path.endsWith('/dashboard') && method == 'GET') {
      if (failDashboardWithCode != null) {
        return _error(503, failDashboardWithCode!, 'Dashboard failed');
      }
      // The backend derives the totals from postings, so the fake does the
      // same arithmetic rather than letting a test state it separately.
      // Equity is excluded for the same reason it is there: it balances
      // every entry, so counting it would net the household to zero.
      final totals = <String, int>{'IDR': 0};
      for (final a in [...accounts, ...createdBalances]) {
        if (a['kind'] == 'equity') continue;
        final currency = a['currency'] as String;
        totals[currency] =
            (totals[currency] ?? 0) + (a['balance_atomic'] as int);
      }
      return _json({
        'household': _household(isNamed: householdNamed),
        'totals_by_currency': totals,
        'accounts': [...accounts, ...createdBalances],
        'recent_transactions': recent,
      }, 200);
    }

    if (path.endsWith('/candidates') && method == 'GET') {
      final start =
          int.tryParse(request.url.queryParameters['cursor'] ?? '0') ?? 0;
      final limit =
          int.tryParse(request.url.queryParameters['limit'] ?? '20') ?? 20;
      final page = candidates.skip(start).take(limit).toList();
      final next = start + page.length;
      return _json({
        'items': page,
        'next_cursor': next < candidates.length ? '$next' : null,
      }, 200);
    }

    if (path.contains('/candidates/') && method == 'GET') {
      final id = path.split('/').last;
      final match = candidates
          .where((candidate) => candidate['id'] == id)
          .firstOrNull;
      if (match == null) {
        return _error(404, 'candidate_not_found', 'Candidate was not found');
      }
      return _json({
        ...match,
        'source': {
          'provider': 'gmail',
          'provider_message_id': 'gmail-test-message',
          'sender_domain': 'jago.com',
          'received_at': DateTime.now().toUtc().toIso8601String(),
          'parser_version': 'test',
          'metadata': {
            'subject':
                'You have made a payment to ${match['recipient_name'] ?? match['proposed']['description']}',
            'issuer': 'Jago',
          },
        },
        'warnings': <String>[],
        'evidence': <Object>[],
        'ledger_transaction_id': null,
      }, 200);
    }

    if (path.contains('/candidates/') && method == 'PATCH') {
      lastCandidateEditBody = jsonDecode(request.body) as Map<String, dynamic>;
      final id = path.split('/').last;
      final match = candidates.where((item) => item['id'] == id).firstOrNull;
      if (match == null) {
        return _error(404, 'candidate_not_found', 'Candidate was not found');
      }
      match['proposed'] = {
        ...match['proposed'] as Map<String, dynamic>,
        ...lastCandidateEditBody!,
      };
      match['version'] = (match['version'] as int) + 1;
      return _json({
        ...match,
        'source': {
          'provider': 'gmail',
          'provider_message_id': 'gmail-test-message',
          'sender_domain': 'jago.com',
          'received_at': DateTime.now().toUtc().toIso8601String(),
          'parser_version': 'test',
          'metadata': <String, dynamic>{},
        },
        'warnings': <String>[],
        'evidence': <Object>[],
        'ledger_transaction_id': null,
      }, 200);
    }

    if (path.contains('/candidates/') && path.endsWith('/confirm')) {
      confirmedCandidateId = _inviteIdIn(path);
      confirmIdempotencyKey = request.headers['Idempotency-Key'];
      lastConfirmBody = jsonDecode(request.body) as Map<String, dynamic>;
      // The same checks, in the same order, as candidates.confirm_candidate.
      if (confirmIdempotencyKey == null || confirmIdempotencyKey!.isEmpty) {
        return _json({
          'error': {
            'code': 'idempotency_key_required',
            'message': 'A valid Idempotency-Key is required',
          },
        }, 400);
      }
      if (lastConfirmBody!['account_id'] == null) {
        return _json({
          'error': {
            'code': 'candidate_account_required',
            'message': 'Choose the account that paid',
          },
        }, 422);
      }
      return _json({'candidate_id': confirmedCandidateId}, 200);
    }

    if (path.endsWith('/candidates/bulk-confirm') && method == 'POST') {
      lastBulkConfirmBody = jsonDecode(request.body) as Map<String, dynamic>;
      final items = (lastBulkConfirmBody!['items'] as List)
          .cast<Map<String, dynamic>>();
      final confirmed = <Map<String, dynamic>>[];
      for (final item in items) {
        confirmedCandidateId = item['candidate_id'] as String;
        lastConfirmBody = item;
        confirmed.add({
          'candidate_id': item['candidate_id'],
          'candidate_state': 'confirmed',
          'transaction_id': 'tx-bulk-${confirmed.length}',
          'replayed': false,
        });
      }
      return _json({'confirmed': confirmed, 'failed': <Object>[]}, 200);
    }

    if (path.endsWith('/candidates/bulk-action') && method == 'POST') {
      lastBulkActionBody = jsonDecode(request.body) as Map<String, dynamic>;
      final items = (lastBulkActionBody!['items'] as List)
          .cast<Map<String, dynamic>>();
      final ids = [for (final item in items) item['candidate_id'] as String];
      if (ids.isNotEmpty && lastBulkActionBody!['action'] == 'reject') {
        rejectedCandidateId = ids.first;
      }
      return _json({'updated_ids': ids, 'failed': <Object>[]}, 200);
    }

    if (path.endsWith('/candidates/bulk-edit') && method == 'POST') {
      lastBulkEditBody = jsonDecode(request.body) as Map<String, dynamic>;
      final items = (lastBulkEditBody!['items'] as List)
          .cast<Map<String, dynamic>>();
      return _json({
        'updated_ids': [for (final item in items) item['candidate_id']],
        'failed': <Object>[],
      }, 200);
    }

    if (path.contains('/candidates/') && path.endsWith('/duplicate')) {
      return _json({'id': _inviteIdIn(path)}, 200);
    }

    if (path.contains('/candidates/') && path.endsWith('/reject')) {
      rejectedCandidateId = _inviteIdIn(path);
      return _json({'id': rejectedCandidateId}, 200);
    }

    if (path.endsWith('/auth/logout')) return http.Response('', 204);

    return _json(
      tokenPayload(
        isNewUser: isNewUser,
        householdNamed: householdNamed,
        withHousehold: withHousehold,
        invites: invites,
      ),
      200,
    );
  });
}

class FakeAuth {
  FakeAuth(this.repository, this.google, this.backend);

  final AuthRepository repository;
  final FakeGoogle google;
  final FakeBackend backend;
}

FakeAuth fakeAuth({
  bool withStoredToken = false,
  bool isNewUser = false,
  bool householdNamed = true,
  bool withHousehold = true,
  int invites = 0,
  bool googleConfigured = true,
  String? failWithCode,
  String? failSetupWithCode,
  String? failInviteWithCode,
  String? googleIdToken = 'google-id-token',
  Object? googleError,
  List<Map<String, dynamic>> members = const [],
  List<Map<String, dynamic>> openInvites = const [],
  List<Map<String, dynamic>> accounts = const [],
  List<Map<String, dynamic>> recent = const [],
  List<Map<String, dynamic>> candidates = const [],
  String? failDashboardWithCode,
  List<Map<String, dynamic>> accountList = const [],
  List<Map<String, dynamic>> transactionHistory = const [],
  List<Map<String, dynamic>> laterTransactionHistory = const [],
  Map<String, dynamic>? inboxAddress,
  Map<String, dynamic>? gmailConnection,
  Map<String, dynamic>? gmailSyncResult,
  String? failTransactionWithCode,
  List<Map<String, dynamic>> trendBuckets = const [],
  int? trendChangeBps,
  int? trendSpendChangeBps,
}) {
  final store = InMemoryTokenStore();
  if (withStoredToken) store.write('refresh-token-that-is-long-enough-for-api');

  final backend = FakeBackend(
    isNewUser: isNewUser,
    householdNamed: householdNamed,
    withHousehold: withHousehold,
    invites: invites,
    failWithCode: failWithCode,
    failSetupWithCode: failSetupWithCode,
    failInviteWithCode: failInviteWithCode,
    members: members,
    openInvites: openInvites,
    accounts: accounts,
    recent: recent,
    candidates: candidates,
    failDashboardWithCode: failDashboardWithCode,
    accountList: accountList,
    transactionHistory: transactionHistory,
    laterTransactionHistory: laterTransactionHistory,
    inboxAddress: inboxAddress,
    gmailConnection: gmailConnection,
    gmailSyncResult: gmailSyncResult,
    failTransactionWithCode: failTransactionWithCode,
    trendBuckets: trendBuckets,
    trendChangeBps: trendChangeBps,
    trendSpendChangeBps: trendSpendChangeBps,
  );
  final google = FakeGoogle(idToken: googleIdToken, error: googleError);

  return FakeAuth(
    AuthRepository(
      client: ApiClient(
        baseUrl: 'http://test.local/api/v1',
        httpClient: backend.build(),
      ),
      store: store,
      google: google,
      googleConfigured: googleConfigured,
    ),
    google,
    backend,
  );
}

/// Convenience for the many tests that only need the repository.
AuthRepository fakeRepository({
  bool withStoredToken = false,
  bool isNewUser = false,
  bool householdNamed = true,
  bool withHousehold = true,
  int invites = 0,
  bool googleConfigured = true,
  String? failWithCode,
  Object? googleError,
  List<Map<String, dynamic>> accounts = const [],
  List<Map<String, dynamic>> recent = const [],
  List<Map<String, dynamic>> candidates = const [],
  String? failDashboardWithCode,
  List<Map<String, dynamic>> accountList = const [],
  List<Map<String, dynamic>> transactionHistory = const [],
  List<Map<String, dynamic>> laterTransactionHistory = const [],
  Map<String, dynamic>? inboxAddress,
  Map<String, dynamic>? gmailConnection,
  Map<String, dynamic>? gmailSyncResult,
  String? failTransactionWithCode,
  List<Map<String, dynamic>> trendBuckets = const [],
  int? trendChangeBps,
  int? trendSpendChangeBps,
}) => fakeAuth(
  withStoredToken: withStoredToken,
  isNewUser: isNewUser,
  householdNamed: householdNamed,
  withHousehold: withHousehold,
  invites: invites,
  googleConfigured: googleConfigured,
  failWithCode: failWithCode,
  googleError: googleError,
  accounts: accounts,
  recent: recent,
  candidates: candidates,
  failDashboardWithCode: failDashboardWithCode,
  accountList: accountList,
  transactionHistory: transactionHistory,
  laterTransactionHistory: laterTransactionHistory,
  inboxAddress: inboxAddress,
  gmailConnection: gmailConnection,
  gmailSyncResult: gmailSyncResult,
  failTransactionWithCode: failTransactionWithCode,
  trendBuckets: trendBuckets,
  trendChangeBps: trendChangeBps,
  trendSpendChangeBps: trendSpendChangeBps,
).repository;

/// One week on the home charts, shaped like the real endpoint's bucket.
Map<String, dynamic> trendBucket({
  required String start,
  required String label,
  int spent = 0,
  int received = 0,
  required int netWorth,
  bool complete = true,
}) => {
  'start': start,
  'end': start,
  'label': label,
  'spent_atomic': spent,
  'received_atomic': received,
  'net_worth_atomic': netWorth,
  'complete': complete,
};

Map<String, dynamic> member({
  required String name,
  required String email,
  String role = 'member',
  bool isYou = false,
}) => {
  'user_id': '55555555-5555-5555-5555-55555555555$role'.substring(0, 36),
  'display_name': name,
  'email': email,
  'role': role,
  'is_you': isYou,
};

Map<String, dynamic> openInvite({
  required String email,
  String role = 'member',
}) => {
  'id': inviteId,
  'email': email,
  'role': role,
  'created_at': '2026-01-01T00:00:00Z',
};

/// Kept so tests can build a canceled-picker error without importing the plugin.
GoogleSignInException canceledPicker() => const GoogleSignInException(
  code: GoogleSignInExceptionCode.canceled,
  description: 'user canceled',
);

int _accountSeq = 0;

Map<String, dynamic> account({
  required String name,
  required int balance,
  String kind = 'cash',
  String currency = 'IDR',
}) {
  // Ids have to differ: a screen that keys widgets by account id would
  // collapse several accounts into one if the fake reused a single id.
  final id = (_accountSeq++).toRadixString(16).padLeft(12, '0');
  return {
    'account_id': '66666666-6666-6666-6666-$id',
    'name': name,
    'kind': kind,
    'currency': currency,
    'balance_atomic': balance,
  };
}

Map<String, dynamic> ledgerEntry({
  required String description,
  required int amount,
  String type = 'expense',
  String currency = 'IDR',
  DateTime? at,
}) => {
  'id': '77777777-7777-7777-7777-777777777777',
  'transaction_type': type,
  'description': description,
  'occurred_at': (at ?? DateTime.now()).toUtc().toIso8601String(),
  'amount_atomic': amount,
  'currency': currency,
};

Map<String, dynamic> candidateJson({
  required String description,
  int? amount,
  String state = 'pending',
  int version = 1,
  int confidenceBps = 9000,
  String id = candidateId,
  String? recipientName,
  String? recipientAccount,
  String? direction = 'expense',
  String? issuer,
  String? accountId,
  String? destinationAccountId,
  String? categoryId,
  List<String> suggestedFields = const [],
  DateTime? occurredAt,
}) => {
  'id': id,
  'state': state,
  'version': version,
  'confidence_bps': confidenceBps,
  'recipient_name': recipientName,
  'recipient_account': recipientAccount,
  'direction': direction,
  'issuer': issuer,
  'suggested_fields': suggestedFields,
  'proposed': {
    'account_id': accountId,
    'amount_atomic': amount,
    'currency': 'IDR',
    'description': description,
    'occurred_at': (occurredAt ?? DateTime.now()).toUtc().toIso8601String(),
    'transaction_type': direction,
    'category_id': categoryId,
    'destination_account_id': destinationAccountId,
  },
  'created_at': DateTime.now().toUtc().toIso8601String(),
};

Map<String, dynamic> ledgerAccount({
  required String name,
  String id = '66666666-6666-6666-6666-666666666666',
  String kind = 'cash',
  String currency = 'IDR',
}) => {
  'id': id,
  'name': name,
  'kind': kind,
  'currency': currency,
  'visibility': 'household',
};

Map<String, dynamic> inboxAddressJson({
  String address = 'rumpun-abc123@mail.example.com',
  String state = 'pending_verification',
  String? verificationCode,
  int messageCount = 0,
}) => {
  'address': address,
  'state': state,
  'verification_code': verificationCode,
  'message_count': messageCount,
  'last_message_at': null,
  'created_at': DateTime.now().toUtc().toIso8601String(),
};
