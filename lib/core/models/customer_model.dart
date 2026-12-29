import 'dart:convert';

/// GET /ops/customers row shape (format_ops_customer_row in
/// class-ajcore-rest-api.php). The web detail view has 8+ panels (payments,
/// Stripe charges, local ledger, profile/1583 docs, files...) — this mobile
/// client deliberately covers the pragmatic subset: identity, portal status
/// + quick actions, active subscriptions, recent service requests. Full
/// billing/document management stays a web-only task.
class Customer {
  final String stripeCustomerId;
  final String customerNumber;
  final String email;
  final String name;
  final String phone;
  final String description;
  final String address; // Stripe `address` (billing)
  final String mailingAddress; // Stripe `shipping` — only on GET /ops/customers/{id}
  final String
  portalStatus; // active | disabled | archived | without_portal_login
  final bool enabledPortal;
  final List<String>
  serviceTypes; // active subscription / local-contract service names
  final String partnerKey; // '' = none (Alliance VO, OPUS, ...)
  final String customerKind; // e.g. 'suite_client'
  final String businessName;
  final String individualName;
  final String pmb;

  const Customer({
    required this.stripeCustomerId,
    required this.customerNumber,
    required this.email,
    required this.name,
    required this.phone,
    required this.description,
    required this.address,
    this.mailingAddress = '',
    required this.portalStatus,
    required this.enabledPortal,
    this.serviceTypes = const [],
    this.partnerKey = '',
    this.customerKind = '',
    this.businessName = '',
    this.individualName = '',
    this.pmb = '',
  });

  factory Customer.fromJson(Map<String, dynamic> json) {
    return Customer(
      stripeCustomerId: json['stripe_customer_id'] as String? ?? '',
      customerNumber: json['customer_number']?.toString() ?? '',
      email: json['email'] as String? ?? '',
      name: json['name'] as String? ?? '',
      phone: json['phone'] as String? ?? '',
      description: json['description'] as String? ?? '',
      address: _formatAddress(json['address']),
      mailingAddress: _formatShipping(json['shipping'], json['name']),
      portalStatus: json['portal_status'] as String? ?? '',
      enabledPortal:
          json['enabled_portal'] == true ||
          json['enabled_portal'].toString() == '1',
      serviceTypes:
          (json['service_types'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      partnerKey: json['partner_key']?.toString() ?? '',
      customerKind: _kindOf(json['metadata']),
      businessName: json['business_name']?.toString() ?? '',
      individualName: json['individual_name']?.toString() ?? '',
      pmb: json['pmb_number']?.toString() ?? '',
    );
  }

  /// metadata arrives as an object or as a JSON string; customer_kind marks e.g. Suite Clients.
  static String _kindOf(dynamic metadata) {
    var m = metadata;
    if (m is String && m.isNotEmpty) {
      try {
        m = jsonDecode(m);
      } catch (_) {
        return '';
      }
    }
    return m is Map ? (m['customer_kind']?.toString() ?? '') : '';
  }

  /// AJCore returns address as a structured object ({line1, line2, city, state,
  /// postal_code, country}), not a flat string — this was previously parsed as
  /// `json['address'] as String?`, which throws a TypeError on every row (a Map
  /// isn't a String) and silently crashed the whole customer list into an error
  /// state. Also defensively handles a plain string, in case a row somewhere
  /// stores it that way instead.
  static String _formatAddress(dynamic value) {
    if (value is String) return value;
    if (value is Map) {
      final parts = [
        value['line1'],
        value['line2'],
        value['city'],
        value['state'],
        value['postal_code'],
      ].map((e) => (e ?? '').toString().trim()).where((e) => e.isNotEmpty);
      return parts.join(', ');
    }
    return '';
  }

  /// shipping = {name, phone, address}; the name leads only when it differs from the customer's.
  static String _formatShipping(dynamic value, dynamic customerName) {
    if (value is! Map) return '';
    final addr = _formatAddress(value['address']);
    if (addr.isEmpty) return '';
    final name = (value['name'] ?? '').toString().trim();
    final phone = (value['phone'] ?? '').toString().trim();
    return [
      if (name.isNotEmpty && name != (customerName ?? '').toString().trim()) name,
      addr,
      if (phone.isNotEmpty) phone,
    ].join('\n');
  }

  /// [query] in a name, email, customer # or PMB, or (4 digits and up) in the phone number.
  bool matches(String query) {
    final q = query.trim().toLowerCase();
    final digits = q.replaceAll(RegExp(r'\D'), '');
    return '$name $businessName $individualName $email $customerNumber $pmb'
            .toLowerCase()
            .contains(q) ||
        (digits.length >= 4 &&
            !q.contains(RegExp(r'[a-z@]')) &&
            phone.replaceAll(RegExp(r'\D'), '').contains(digits));
  }

  String get displayName =>
      name.isNotEmpty ? name : (email.isNotEmpty ? email : stripeCustomerId);

  // Keyed by stripeCustomerId for Riverpod .family caching.
  @override
  bool operator ==(Object other) =>
      other is Customer && other.stripeCustomerId == stripeCustomerId;

  @override
  int get hashCode => stripeCustomerId.hashCode;
}

/// A trimmed view of GET /ops/customers/{id}'s aggregate response — only the
/// fields the mobile detail screen actually shows.
class CustomerDetail {
  final Customer customer;
  final String businessName;
  final String individualName;
  final List<CustomerService> services;
  final List<CustomerService> oneTimeServices; // paid once, e.g. LLC Setup
  final List<CustomerServiceRequestSummary> serviceRequests;
  final List<CustomerPayment> payments; // newest first

  const CustomerDetail({
    required this.customer,
    required this.businessName,
    required this.individualName,
    required this.services,
    required this.oneTimeServices,
    required this.serviceRequests,
    required this.payments,
  });

  factory CustomerDetail.fromJson(Map<String, dynamic> json) {
    final customerJson = json['customer'] as Map<String, dynamic>? ?? {};
    return CustomerDetail(
      customer: Customer.fromJson(customerJson),
      businessName: customerJson['business_name'] as String? ?? '',
      individualName: customerJson['individual_name'] as String? ?? '',
      // json['subscriptions'] are raw Stripe rows without a name; 'services' is what the web shows.
      services: [
        for (final e
            in ((json['services'] as Map?)?['subscriptions'] as List?) ??
                const [])
          CustomerService.fromJson(e as Map),
        for (final e in (json['tracking_services'] as List?) ?? const [])
          CustomerService.fromJson(e as Map),
      ],
      oneTimeServices: [
        for (final e
            in ((json['services'] as Map?)?['one_time_services'] as List?) ??
                const [])
          CustomerService.fromJson(e as Map),
      ],
      payments: [
        for (final e in (json['transactions'] as List?) ?? const [])
          CustomerPayment.fromJson(e as Map),
      ]..sort((a, b) => b.sortDate.compareTo(a.sortDate)),
      serviceRequests: (json['service_requests'] as List<dynamic>? ?? [])
          .map(
            (e) => CustomerServiceRequestSummary.fromJson(
              e as Map<String, dynamic>,
            ),
          )
          .toList(),
    );
  }
}

/// "2026-12-18 09:00:00" as "12/18/2026"; anything else as it is.
String _day(dynamic value) {
  final text = value?.toString() ?? '';
  final d = text.length < 10 ? null : DateTime.tryParse(text.substring(0, 10));
  return d == null ? text : '${d.month}/${d.day}/${d.year}';
}

class CustomerService {
  final String name;
  final String price;
  final String status;
  final String nextBilling;

  CustomerService.fromJson(Map json)
    : name = json['service_name']?.toString() ?? 'Service',
      price = _price(json),
      status = json['status']?.toString() ?? '',
      nextBilling = _day(json['next_billing_date']);

  static String _price(Map json) {
    final price = json['price']?.toString() ?? '';
    final amount = (json['amount']?.toString() ?? '').replaceFirst(r'$', '');
    return price.isNotEmpty || amount.isEmpty ? price : '\$$amount';
  }
}

class CustomerPayment {
  final double amount;
  final String description;
  final String status;
  final String date;
  final String sortDate;

  CustomerPayment.fromJson(Map json)
    : amount = double.tryParse(json['amount']?.toString() ?? '') ?? 0,
      description = json['description']?.toString() ?? '',
      status = (json['refund_status']?.toString() ?? '').contains('refunded')
          ? json['refund_status'].toString()
          : json['status']?.toString() ?? '',
      date = _day(json['transaction_date']),
      sortDate = json['transaction_date']?.toString() ?? '';
}

class CustomerServiceRequestSummary {
  final int id;
  final String requestNumber;
  final String serviceName;
  final String status;
  final String serviceStatus;

  const CustomerServiceRequestSummary({
    required this.id,
    required this.requestNumber,
    required this.serviceName,
    required this.status,
    required this.serviceStatus,
  });

  factory CustomerServiceRequestSummary.fromJson(Map<String, dynamic> json) =>
      CustomerServiceRequestSummary(
        id: int.tryParse(json['id']?.toString() ?? '0') ?? 0,
        requestNumber: json['service_request_number'] as String? ?? '',
        serviceName:
            (json['service_name'] ?? json['title'])?.toString() ?? '',
        status: json['status'] as String? ?? '',
        serviceStatus: json['service_status'] as String? ?? '',
      );
}

/// A Rentec Direct tenant (residential side, AJCore-RA sites) found by
/// [OpsApi.searchRentecTenants]. Mirrors AJOps' /api/rentec/tenant-search row.
/// Not an AJCore customer: linking a lead to one closes it against the
/// tenant's name with a reference back to the tenant; nothing is created.
class RentecTenant {
  final String account;
  final String accountLabel;
  final int renterId;
  final String name;
  final String company;
  final String email;
  final String phone;

  const RentecTenant({
    required this.account,
    required this.accountLabel,
    required this.renterId,
    required this.name,
    required this.company,
    required this.email,
    required this.phone,
  });

  /// Name the lead is closed against (same rule as AJOps web: company first).
  String get displayName => company.isNotEmpty ? company : name;
}
