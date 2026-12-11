import 'dart:convert';
import 'package:dio/dio.dart';
import '../../core/api/api_client.dart';
import '../../core/api/api_endpoints.dart';

/// Rentec work orders, the same data and workflow as AJOps' Rentec → Work Orders (AJCore-RA `/ops/rentec`).
/// AJCore-RA serves its local Rentec copy (kept by the 10-minute Rentec Sync); `refresh` asks it to re-read Rentec.
class RentecApi {
  RentecApi._();
  static final instance = RentecApi._();

  Dio get _dio => ApiClient.instance.dio;

  static String _s(dynamic v) => v == null ? '' : v.toString().trim();

  /// Every work order (all statuses) from every configured Rentec account.
  Future<List<WorkOrder>> workOrders({bool refresh = false}) async {
    Future<Map<String, dynamic>> fetch(String account) async {
      final resp = await _dio.get(ApiEndpoints.rentec, queryParameters: {
        'account': account,
        'resource': 'work_orders',
        'statuses': 'OpenU,OpenA,Parts,Work,Finalized,Closed',
        if (refresh) 'refresh': '1',
      });
      return resp.data is Map<String, dynamic> ? resp.data as Map<String, dynamic> : <String, dynamic>{};
    }

    final first = await fetch('1');
    final accounts = (first['accounts'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .where((a) => a['configured'] == true || _s(a['configured']) == '1')
        .map((a) => (id: _s(a['id']), label: _s(a['label'])))
        .where((a) => a.id.isNotEmpty)
        .toList();
    final pages = await Future.wait(accounts.map((a) async => (a: a, data: a.id == '1' ? first : await fetch(a.id))));
    final out = <WorkOrder>[];
    for (final page in pages) {
      for (final row in (page.data['rows'] as List<dynamic>? ?? const []).whereType<Map>()) {
        out.add(WorkOrder.fromRow(Map<String, dynamic>.from(row), page.a.id, page.a.label));
      }
    }
    out.sort((a, b) => b.received.compareTo(a.received));
    return out;
  }

  /// The configured Rentec accounts (id + label), as every `/ops/rentec` list reply carries them.
  Future<List<({String id, String label})>> accounts() async {
    final resp = await _dio.get(ApiEndpoints.rentec, queryParameters: {'account': '1', 'resource': 'banks'});
    final data = resp.data is Map ? resp.data as Map : const {};
    return (data['accounts'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .where((a) => a['configured'] == true || _s(a['configured']) == '1')
        .map((a) => (id: _s(a['id']), label: _s(a['label'])))
        .toList();
  }

  /// Properties (with their current `renters`), tenants and vendors of one account, for the New Work Order form.
  Future<({List<Map<String, dynamic>> properties, List<Map<String, dynamic>> tenants, List<Map<String, dynamic>> vendors})> workOrderOptions(String account) async {
    final resp = await _dio.get('${ApiEndpoints.rentec}/work-order-options', queryParameters: {'account': account});
    final data = resp.data is Map ? resp.data as Map : const {};
    List<Map<String, dynamic>> list(String key) => (data[key] as List<dynamic>? ?? const []).whereType<Map>().map((r) => Map<String, dynamic>.from(r)).toList();
    return (properties: list('properties'), tenants: list('tenants'), vendors: list('vendors'));
  }

  /// Creates a Rentec work order (same endpoint as AJOps' NEW). Returns its number and the fields Rentec ignored.
  Future<({String number, List<String> ignored})> createWorkOrder(Map<String, dynamic> payload) async {
    final resp = await _dio.post('${ApiEndpoints.rentec}/work-orders', data: jsonEncode(payload), options: Options(contentType: 'application/json'));
    final data = resp.data is Map ? resp.data as Map : const {};
    final wo = data['work_order'] is Map ? data['work_order'] as Map : const {};
    return (number: _s(wo['wo_number']), ignored: (data['ignored'] as List<dynamic>? ?? const []).map(_s).toList());
  }

  /// Rows of one Rentec list (banks, accounts…) for one account.
  Future<List<Map<String, dynamic>>> rows(String account, String resource) async {
    final resp = await _dio.get(ApiEndpoints.rentec, queryParameters: {'account': account, 'resource': resource});
    final data = resp.data is Map ? resp.data as Map : const {};
    return (data['rows'] as List<dynamic>? ?? const []).whereType<Map>().map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// Uploads a file to Rentec, on a work order or on a posted expense (transaction).
  Future<void> upload({required String account, required String path, required String fileName, int? workorderId, int? transactionId}) async {
    final form = FormData.fromMap({
      'account': account,
      'file': await MultipartFile.fromFile(path, filename: fileName),
      if (workorderId != null) 'workorder_id': '$workorderId',
      if (transactionId != null) 'transaction_id': '$transactionId',
    });
    await _dio.post('${ApiEndpoints.rentec}/files', data: form);
  }

  /// Posts the invoice as a Rentec expense; AJCore-RA puts the WO tag at the start of the memo (`WO #number`) and the pay link
  /// at its end. Returns the new transaction id (0 if Rentec's reply carries none).
  Future<int> postExpense(Map<String, dynamic> payload) async {
    final resp = await _dio.post('${ApiEndpoints.rentec}/records/expenses', data: jsonEncode(payload), options: Options(contentType: 'application/json'));
    final data = resp.data is Map ? resp.data as Map : const {};
    var record = data['record'];
    if (record is List && record.isNotEmpty) record = record.first;
    if (record is! Map) return 0;
    final id = _s(record['transaction_id']).isNotEmpty ? _s(record['transaction_id']) : _s(record['id']).replaceAll(RegExp(r'^transaction:'), '');
    return int.tryParse(id.replaceAll(RegExp(r'\D'), '')) ?? 0;
  }
}

/// Invoice file names, same as AJOps: `property_WO-or-transaction_date_amount_memo.ext`.
String invoiceFileName(String original, {required String property, required String ref, required String date, String amount = '', String memo = '', int index = 0}) {
  String slug(String v, [int max = 60]) {
    final s = v.replaceAll(RegExp(r'[^A-Za-z0-9.]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return (s.length > max ? s.substring(0, max) : s).replaceAll(RegExp(r'-+$'), '');
  }

  final ext = RegExp(r'\.[A-Za-z0-9]{1,8}$').firstMatch(original)?.group(0)?.toLowerCase() ?? '';
  final amt = double.tryParse(amount)?.abs().toStringAsFixed(2) ?? '';
  final name = [slug(property, 20), slug(ref, 20), date.replaceAll(RegExp(r'[^0-9-]'), ''), amt, slug(memo)].where((p) => p.isNotEmpty).join('_');
  return '${name.isEmpty ? 'invoice' : name}${index > 0 ? '_${index + 1}' : ''}$ext';
}

class WorkOrderNote {
  final String text;
  final String date;
  final bool private;
  const WorkOrderNote(this.text, this.date, this.private);
}

class WorkOrder {
  final String account;
  final String accountLabel;
  final String rentecWeb;
  final int workorderId;
  final String number;
  final String status; // OpenU / OpenA / Parts / Work / Finalized / Closed
  final String woStatus; // AJOps workflow: OPEN / UNPD / PAID
  final String propertyRenter;
  final String address;
  final String renter;
  final String issue;
  final String details;
  final String assignedTo;
  final String received;
  final double cost;
  final int propertyId;
  final int vendorId;
  final int filesCount;
  final List<WorkOrderNote> notes;
  final Map<String, dynamic>? expense; // transaction_id, status, amount, date, memo, pay_url, bank, property_id

  const WorkOrder({
    required this.account,
    required this.accountLabel,
    required this.rentecWeb,
    required this.workorderId,
    required this.number,
    required this.status,
    required this.woStatus,
    required this.propertyRenter,
    required this.address,
    required this.renter,
    required this.issue,
    required this.details,
    required this.assignedTo,
    required this.received,
    required this.cost,
    required this.propertyId,
    required this.vendorId,
    required this.filesCount,
    required this.notes,
    required this.expense,
  });

  static String _s(dynamic v) => v == null ? '' : v.toString().trim();

  factory WorkOrder.fromRow(Map<String, dynamic> r, String account, String accountLabel) {
    final raw = _s(r['status']);
    final status = raw == 'Unassigned' ? 'OpenU' : raw == 'Assigned' ? 'OpenA' : raw;
    final notes = (r['_notes'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((n) => WorkOrderNote(_s(n['text']), _s(n['date']), n['private'] == true))
        .where((n) => n.text.isNotEmpty)
        .toList();
    return WorkOrder(
      account: account,
      accountLabel: accountLabel,
      // Carries the Rentec account number (/u/<number>/), so links open in the right account.
      rentecWeb: _s(r['_rentec_web']).isNotEmpty ? _s(r['_rentec_web']) : 'https://secure.rentecdirect.com/owners/',
      workorderId: int.tryParse(_s(r['workorder_id'])) ?? 0,
      number: _s(r['wo_number']),
      status: status,
      // Older AJCore-RA builds sent NEW / INV: both mean OPEN (no invoice posted yet).
      woStatus: const {'UNPD', 'PAID'}.contains(_s(r['_wo_status'])) ? _s(r['_wo_status']) : 'OPEN',
      propertyRenter: _s(r['_property_renter']),
      address: _s(r['_address']),
      renter: _s(r['_renter_name']),
      issue: _s(r['_description']).isNotEmpty ? _s(r['_description']) : _s(r['short_desc']),
      details: _s(r['_details']),
      assignedTo: _s(r['_assigned_to']),
      received: _s(r['date_received']).length >= 10 ? _s(r['date_received']).substring(0, 10) : _s(r['date_received']),
      cost: double.tryParse(_s(r['cost'])) ?? 0,
      propertyId: int.tryParse(_s(r['property_id'])) ?? 0,
      vendorId: int.tryParse(_s(r['vendor_id'])) ?? 0,
      filesCount: int.tryParse(_s(r['_files_count'])) ?? 0,
      notes: notes,
      expense: r['_expense'] is Map ? Map<String, dynamic>.from(r['_expense'] as Map) : null,
    );
  }

  bool get canPost => woStatus == 'OPEN';
  bool get isClosed => status == 'Closed';
  String get payUrl => _s(expense?['pay_url']);

  /// Rentec's own pages (URLs confirmed from Rentec). Its API cannot edit an expense or a work order, so
  /// "Mark Paid" (change the Bank) and "Close Work Order" happen there.
  String get transactionUrl {
    final id = _s(expense?['transaction_id']);
    return id.isEmpty || id == '0' ? '' : '${rentecWeb}edit_transaction.php?transaction_id=$id&ref_property_id=${_s(expense?['property_id'])}';
  }

  String get workOrderUrl => '${rentecWeb}workorder_edit.php?workorder_id=$workorderId';
  double get expenseAmount => double.tryParse(_s(expense?['amount'])) ?? 0;
}

/// Rentec status codes, as on AJOps.
const kWoStatusCodes = {
  'OpenU': (code: 'UN', label: 'Unassigned'),
  'OpenA': (code: 'AS', label: 'Assigned'),
  'Parts': (code: 'PT', label: 'Parts on Order'),
  'Work': (code: 'WIP', label: 'In Progress'),
  'Finalized': (code: 'FIN', label: 'Finalized'),
  'Closed': (code: 'CL', label: 'Closed'),
};

/// AJOps workflow, in order: label shown on the card, and what it means.
const kWoWorkflow = {
  'OPEN': (label: 'OPEN', hint: 'No invoice posted yet'),
  'UNPD': (label: 'UNPAID', hint: 'Posted to Unpaid Invoices'),
  'PAID': (label: 'PAID', hint: 'Paid (moved to a real bank in Rentec)'),
};
