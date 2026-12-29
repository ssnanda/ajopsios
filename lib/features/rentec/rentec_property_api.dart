import 'dart:convert';
import 'package:dio/dio.dart';
import '../../core/api/ajops_api.dart';
import '../../core/api/api_client.dart';
import '../../core/api/api_endpoints.dart';
import '../../core/api/api_interceptors.dart';
import '../../core/config/site_url.dart';
import '../../core/storage/secure_storage.dart';
import '../../core/utils/error_utils.dart';
import 'rentec_api.dart';

String _s(dynamic v) => v == null ? '' : v.toString().trim();
int _i(dynamic v) => int.tryParse(_s(v)) ?? 0;
double? _d(dynamic v) => v == null ? null : double.tryParse(_s(v));

String usd(double v, {bool cents = true}) {
  final parts = v.toStringAsFixed(cents ? 2 : 0).split('.');
  final whole = parts.first.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
  return '\$$whole${parts.length > 1 ? '.${parts.last}' : ''}';
}

/// "2027-02-28" as "2/28/2027".
String shortDay(String iso) {
  final d = iso.length < 10 ? null : DateTime.tryParse(iso.substring(0, 10));
  return d == null ? iso : '${d.month}/${d.day}/${d.year}';
}

/// "2026-12-18" as "Dec 18, 2026".
String longDay(String iso) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final d = DateTime.tryParse(iso);
  return d == null ? iso : '${months[d.month - 1]} ${d.day}, ${d.year}';
}

String todayIso() {
  final n = DateTime.now();
  return '${n.year}-${'${n.month}'.padLeft(2, '0')}-${'${n.day}'.padLeft(2, '0')}';
}

/// Leases and tenants, as on AJOps' /leases and Rentec → Tenants. Everything is read from AJCore-RA's synced copy of Rentec.
class RentecPropertyApi {
  RentecPropertyApi._();
  static final instance = RentecPropertyApi._();

  Dio get _dio => ApiClient.instance.dio;

  Future<LeaseList> leases() async {
    final resp = await _dio.get(ApiEndpoints.leases, queryParameters: {'residential': '1'});
    final data = resp.data is Map ? resp.data as Map : const {};
    final web = data['rentec_web'] is Map ? data['rentec_web'] as Map : const {};
    final due = data['due_days'] is Map ? data['due_days'] as Map : const {};
    final dueSuite = due['suite'] == null ? 90 : _i(due['suite']);
    final dueResidential = due['residential'] == null ? 60 : _i(due['residential']);
    return LeaseList(
      leases: [
        for (final row in (data['leases'] as List<dynamic>? ?? const []).whereType<Map>())
          Lease.fromRow(row, _s(web[_s(row['account'])]), row['kind'] == 'residential' ? dueResidential : dueSuite),
      ],
      dueSuite: dueSuite,
      dueResidential: dueResidential,
      residentialError: _s(data['residential_error']),
    );
  }

  /// Re-reads these lists from Rentec for one account, or for every configured one.
  Future<void> sync(List<String> resources, {String? account}) async {
    final accounts = account != null ? [account] : (await RentecApi.instance.accounts()).map((a) => a.id).toList();
    for (final id in accounts) {
      for (final resource in resources) {
        await _dio.post('${ApiEndpoints.rentec}/sync', data: jsonEncode({'account': id, 'resource': resource}), options: Options(contentType: 'application/json'));
      }
    }
  }

  /// Every tenant of every configured account.
  Future<List<Tenant>> tenants({bool refresh = false}) async {
    Future<Map> fetch(String account) async {
      final resp = await _dio.get(ApiEndpoints.rentec, queryParameters: {'account': account, 'resource': 'tenants', if (refresh) 'refresh': '1'});
      return resp.data is Map ? resp.data as Map : const {};
    }

    final first = await fetch('1');
    final ids = [
      for (final a in (first['accounts'] as List<dynamic>? ?? const []).whereType<Map>())
        if (a['configured'] == true || _s(a['configured']) == '1') _s(a['id']),
    ];
    final pages = await Future.wait(ids.map((id) async => (id: id, data: id == '1' ? first : await fetch(id))));
    return [
      for (final page in pages)
        for (final row in (page.data['rows'] as List<dynamic>? ?? const []).whereType<Map>()) Tenant.fromRow(row, page.id),
    ];
  }

  /// AJOps keeps the Eviction list, one per site, and wants to be told which one is meant.
  Future<Map<String, String>> _listHeaders() async {
    final site = normalizeSiteUrl(await SecureStorage.instance.getSiteUrl() ?? '');
    return {'X-Scra-Scope': Uri.encodeComponent('eviction:v2:$site')};
  }

  static const _listPath = '/api/rentec/scra';

  static Map<String, TenantCase> _parseCases(dynamic raw) => {
        if (raw is Map)
          for (final e in raw.entries)
            if (e.value is Map) '${e.key}': TenantCase.fromJson(e.value as Map),
      };

  /// The cases from AJOps itself, or from AJCore's copy (view only) when AJOps cannot be reached.
  Future<CaseList> caseList() async {
    try {
      final resp = await AjopsApi.instance.get(_listPath, query: {'view': 'cases'}, headers: await _listHeaders());
      final data = resp.data as Map;
      return CaseList(_parseCases(data['cases']), canEdit: data['canEdit'] == true);
    } catch (e) {
      return CaseList(await cases() ?? const {}, problem: friendlyError(e));
    }
  }

  /// Records a result for everyone in [members] who has a case, as Tenants in AJOps does. Returns the new list.
  Future<CaseList> saveCase(List<Tenant> members, {required String status, String date = '', String judged = '', String note = '', String time = '', String room = ''}) async {
    final current = await caseList();
    if (current.problem.isNotEmpty) throw ApiException(statusCode: 0, message: current.problem);
    // A tenant without a case would be added to the list, which needs their full Rentec record: only AJOps does that.
    final held = members.where((t) => current.cases.containsKey(t.key)).toList();
    if (held.isEmpty) throw const ApiException(statusCode: 0, message: 'This case is no longer on the Eviction list.');
    final resp = await AjopsApi.instance.post(
      _listPath,
      {
        'change': {'status': status, 'date': date, 'judged': judged, 'note': note, 'time': time, 'room': room},
        'tenants': [
          for (final t in held) {'account': t.account, 'label': '', 'renterId': t.renterId, 'key': t.key, 'name': t.name, 'properties': const [], 'row': const <String, dynamic>{}},
        ],
      },
      headers: await _listHeaders(),
    );
    return CaseList(_parseCases((resp.data as Map)['cases']), canEdit: true);
  }

  /// Where each eviction case stands, by tenant key. Null until AJOps has sent them once, or on an older AJCore-RA.
  Future<Map<String, TenantCase>?> cases() async {
    try {
      final resp = await _dio.get('${ApiEndpoints.rentec}/cases');
      final raw = resp.data is Map ? (resp.data as Map)['cases'] : null;
      if (raw is! Map) return raw is List ? {} : null;
      return {
        for (final e in raw.entries)
          if (e.value is Map) '${e.key}': TenantCase.fromJson(e.value as Map),
      };
    } on DioException {
      return null;
    }
  }
}

// ── Leases ──────────────────────────────────────────────────────────────────

class LeaseList {
  final List<Lease> leases;
  final int dueSuite;
  final int dueResidential;
  final String residentialError;
  const LeaseList({required this.leases, required this.dueSuite, required this.dueResidential, required this.residentialError});
}

class Lease {
  final bool residential;
  final String account;
  final String unit;
  final String address;
  final String client;
  final List<String> roommates;
  final String status;
  final String moveIn;
  final String start;
  final String end;
  final int? daysLeft;
  final double? rent;
  final double? deposit;
  final int renterId;
  final int propertyId;
  final String web;

  /// Days before its end from which a lease counts as ending soon (residential and suites differ).
  final int dueDays;

  const Lease({
    required this.residential,
    required this.account,
    required this.unit,
    required this.address,
    required this.client,
    required this.roommates,
    required this.status,
    required this.moveIn,
    required this.start,
    required this.end,
    required this.daysLeft,
    required this.rent,
    required this.deposit,
    required this.renterId,
    required this.propertyId,
    required this.web,
    required this.dueDays,
  });

  factory Lease.fromRow(Map r, String web, int dueDays) => Lease(
        residential: r['kind'] == 'residential',
        account: _s(r['account']),
        unit: _s(r['suite']),
        address: _s(r['address']),
        client: _s(r['customer_name']).isNotEmpty ? _s(r['customer_name']) : _s(r['customer_id']),
        roommates: [for (final p in (r['roommates'] as List<dynamic>? ?? const []).whereType<Map>()) _s(p['name'])],
        status: _s(r['status']),
        moveIn: _s(r['move_in']),
        start: _s(r['lease_start']),
        end: _s(r['lease_end']),
        daysLeft: r['days_left'] == null ? null : _i(r['days_left']),
        rent: _d(r['rent']),
        deposit: _d(r['deposit']),
        renterId: _i(r['renter_id']),
        propertyId: _i(r['property_id']),
        web: web.isNotEmpty ? web : 'https://secure.rentecdirect.com/owners/',
        dueDays: dueDays,
      );

  bool get isDue => daysLeft != null && daysLeft! <= dueDays;

  /// Rentec's Modify Lease page: its API cannot change a lease.
  String get updateUrl => renterId == 0 || propertyId == 0
      ? ''
      : '${web}modify_lease.php?tenant_id=$renterId&property_id=$propertyId&ts=${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
}

// ── Tenants: the same rules as AJOps' tenantCases.ts and evictionStatus.ts. Change them together. ──

/// A residential tenant who owes less than this is not listed as behind.
const kMinResidential = 400;

class Tenant {
  final String account;
  final int renterId;
  final String name;
  final String email;
  final String phone;
  final double balance;
  final String group;
  final bool active;
  final int propertyId;
  final String place;
  final String premises;
  final String lastNotice;
  final String rentecUrl;
  final int subtenantOf;
  final List<int> subtenants;

  const Tenant({
    required this.account,
    required this.renterId,
    required this.name,
    required this.email,
    required this.phone,
    required this.balance,
    required this.group,
    required this.active,
    required this.propertyId,
    required this.place,
    required this.premises,
    required this.lastNotice,
    required this.rentecUrl,
    required this.subtenantOf,
    required this.subtenants,
  });

  factory Tenant.fromRow(Map r, String account) {
    final person = [_s(r['f_name']), _s(r['l_name'])].where((p) => p.isNotEmpty).join(' ');
    return Tenant(
      account: account,
      renterId: _i(r['renter_id']),
      name: person.isNotEmpty ? person : _s(r['company']),
      email: _s(r['email']),
      phone: _s(r['phone']).isNotEmpty ? _s(r['phone']) : _s(r['mphone']),
      balance: _d(r['balance']) ?? 0,
      group: _s(r['_group']),
      active: r['_active'] != false,
      propertyId: _i(r['_property_id']),
      place: _s(r['_place']),
      premises: _s(r['_premises']),
      lastNotice: _s(r['_last_notice']),
      rentecUrl: _s(r['_rentec_url']),
      subtenantOf: _i(r['subtenant_of']),
      subtenants: [for (final s in (r['subtenants'] is List ? r['subtenants'] as List : const [])) _i(s)],
    );
  }

  String get key => '$account:$renterId';
  double get owed => balance < 0 ? -balance : 0;
  bool get isBehind => owed > 0 && (group != 'Residential' || owed >= kMinResidential);
}

class CaseList {
  final Map<String, TenantCase> cases;
  final bool canEdit;

  /// Why this is only AJCore's copy; '' when AJOps answered.
  final String problem;
  const CaseList(this.cases, {this.canEdit = false, this.problem = ''});
}

class TenantCase {
  final String date;
  final String status;
  final String judged;

  /// Court date it had before it was continued or given time.
  final String from;
  final String note;

  /// Of the court date or padlocking it is waiting for: HH:MM (24-hour), and the courtroom.
  final String time;
  final String room;
  const TenantCase(this.date, this.status, this.judged, this.from, this.note, {this.time = '', this.room = ''});

  /// Court date, or the day of the judgment; '' while there is none.
  String get courtDay {
    final day = judged.isNotEmpty ? judged : switch (kind) { 'hold' => from, 'lockout' => '', _ => date };
    return day == 'new-filing' ? '' : day;
  }

  factory TenantCase.fromJson(Map json) {
    final stage = json['stage'] is Map ? json['stage'] as Map : const {};
    return TenantCase(_s(json['date']), _s(stage['status']), _s(stage['judged']), _s(stage['from']), _s(json['note']), time: _s(json['time']), room: _s(json['room']));
  }

  /// court | judgment | writ | lockout | hold | closed
  String get kind => switch (status) {
        'judgment' || 'writ' || 'lockout' || 'hold' => status,
        'dismissed' || 'closed' => 'closed',
        _ => 'court',
      };
  bool get isOpen => kind != 'closed';
  bool get _noDate => date == 'new-filing';

  /// What has to happen now that the date has come; '' when nothing does.
  String get due {
    final today = todayIso();
    return switch (kind) {
      'court' when !_noDate && date.compareTo(today) < 0 => 'Result needed',
      'judgment' when !_noDate && date.compareTo(today) <= 0 => 'File writ',
      'hold' when !_noDate && date.compareTo(today) <= 0 => 'Decide',
      'lockout' when !_noDate && date.compareTo(today) < 0 => 'Close case',
      _ => '',
    };
  }

  /// "9:00 AM · Courtroom 5A"; '' when neither is known.
  String get hearing => [if (time.isNotEmpty) clockText(time), if (room.isNotEmpty) 'Courtroom $room'].join(' · ');

  static String clockText(String time) {
    final parts = time.split(':');
    final hour = int.tryParse(parts.first) ?? 0;
    return '${hour % 12 == 0 ? 12 : hour % 12}:${parts.last} ${hour < 12 ? 'AM' : 'PM'}';
  }

  String get text => switch (kind) {
        'judgment' => 'File writ ${longDay(date)}',
        'writ' => 'Writ filed ${longDay(date)}',
        'lockout' => 'Padlocking ${longDay(date)}${hearing.isEmpty ? '' : ', $hearing'}',
        'hold' => 'Giving time to ${longDay(date)}',
        'closed' => status == 'dismissed' ? 'Dismissed' : 'Closed',
        _ => _noDate ? 'New filing' : '${status == 'continued' ? 'Continued to' : 'Court'} ${longDay(date)}${hearing.isEmpty ? '' : ', $hearing'}',
      };
}

/// People on one lease, or at one residential property: one line, balance once (Rentec keeps it on one of them).
class Household {
  final List<Tenant> members;
  final List<TenantCase> cases;
  const Household(this.members, this.cases);

  Tenant get first => members.first;
  double get owed => members.fold(0, (sum, t) => sum + t.owed);
  bool get isBehind => members.any((t) => t.isBehind);
  List<TenantCase> get openCases => cases.where((c) => c.isOpen).toList();
  String get due => openCases.map((c) => c.due).firstWhere((d) => d.isNotEmpty, orElse: () => '');

  /// Same numbers as the tiles in AJOps (inFilter in tenantCases.ts). 'everyone' also has those who owe nothing.
  bool inView(String view) => switch (view) {
        'everyone' => true,
        'behind' => isBehind,
        'none' => isBehind && openCases.isEmpty,
        'due' => due.isNotEmpty,
        _ => openCases.any((c) => c.kind == view),
      };
  String get place => members.map((t) => t.place).firstWhere((p) => p.isNotEmpty, orElse: () => '');
  String get premises => members.map((t) => t.premises).firstWhere((p) => p.isNotEmpty, orElse: () => '');
  String get lastNotice => (members.map((t) => t.lastNotice).toList()..sort()).last;
  TenantCase? get shownCase => openCases.firstOrNull ?? cases.firstOrNull;

  static List<Household> group(List<Tenant> rows, Map<String, TenantCase> cases) {
    final primary = <String, String>{
      for (final t in rows)
        for (final sub in t.subtenants) '${t.account}:$sub': t.key,
    };
    final homes = {for (final t in rows) t.key: t.subtenantOf > 0 ? '${t.account}:${t.subtenantOf}' : primary[t.key] ?? t.key};
    final same = <String, String>{};
    String resolve(String home) {
      while (same.containsKey(home)) {
        home = same[home]!;
      }
      return home;
    }

    final atProperty = <String, String>{};
    for (final t in rows) {
      if (t.group != 'Residential' || !t.active || t.propertyId == 0) continue;
      final property = '${t.account}:${t.propertyId}';
      final home = resolve(homes[t.key]!);
      final first = resolve(atProperty[property] ?? home);
      if (first != home) same[home] = first;
      atProperty[property] = first;
    }
    final members = <String, List<Tenant>>{};
    for (final t in rows) {
      members.putIfAbsent(resolve(homes[t.key]!), () => []).add(t);
    }
    return [
      for (final list in members.values)
        () {
          list.sort((a, b) => b.owed.compareTo(a.owed));
          final held = list.map((t) => cases[t.key]).whereType<TenantCase>().toList();
          return Household(list, held);
        }(),
    ];
  }
}
