import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/customer_model.dart';
import '../../../core/widgets/error_state.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../../../core/widgets/status_badge.dart';
import '../../../core/widgets/tab_widgets.dart';
import '../providers/customer_detail_provider.dart';

/// One customer, over the list: contact first, then what they have, what is open, and what they paid.
class CustomerSheet extends ConsumerWidget {
  final Customer customer;
  final ScrollController scroll;

  /// Registered Agent emails only on sites that offer it.
  final bool registeredAgent;
  const CustomerSheet({super.key, required this.customer, required this.scroll, required this.registeredAgent});

  Future<void> _run(BuildContext context, WidgetRef ref, String action, String? question, {Map<String, String>? extra}) async {
    if (question != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(question),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final problem = await ref.read(customerDetailProvider(customer.stripeCustomerId).notifier).runAction(action, extra: extra);
    if (context.mounted) toast(context, problem ?? 'Done.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(customerDetailProvider(customer.stripeCustomerId));
    final d = state.detail;
    final c = d?.customer ?? customer;
    final muted = TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant);
    final business = d?.businessName ?? customer.businessName, person = d?.individualName ?? customer.individualName;

    return ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), children: [
      Text(c.displayName, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      ContactButtons(name: c.displayName, phone: c.phone, email: c.email, address: c.address),
      const SizedBox(height: 6),
      if (business != c.displayName) DetailRow('Business', business),
      if (person != c.displayName) DetailRow('Contact', person),
      DetailRow('Phone', c.phone),
      DetailRow('Email', c.email),
      DetailRow('Billing addr.', c.address),
      DetailRow('Mailing addr.', c.mailingAddress),
      DetailRow('PMB', customer.pmb),
      DetailRow('Customer #', customer.customerNumber),
      if (d == null)
        SizedBox(height: 160, child: state.error != null ? ErrorState(message: state.error!, onRetry: ref.read(customerDetailProvider(customer.stripeCustomerId).notifier).load) : const AjLoadingIndicator())
      else ...[
        const SectionTitle('Services'),
        if (d.services.isEmpty) Text('None', style: muted),
        for (final s in d.services)
          _Line(
            title: s.name,
            detail: [s.price, if (s.nextBilling.isNotEmpty) 'next ${s.nextBilling}'].where((t) => t.isNotEmpty).join(' · '),
            trailing: s.status.isEmpty ? null : StatusBadge.fromStatus(s.status),
          ),
        if (d.serviceRequests.isNotEmpty) const SectionTitle('Requests'),
        for (final r in d.serviceRequests.take(5))
          _Line(title: r.serviceName.isEmpty ? 'Request' : r.serviceName, detail: r.requestNumber.isEmpty ? '#${r.id}' : r.requestNumber, trailing: r.serviceStatus.isEmpty ? null : StatusBadge.fromStatus(r.serviceStatus)),
        if (d.payments.isNotEmpty) const SectionTitle('Payments'),
        for (final p in d.payments.take(5))
          _Line(title: '\$${p.amount.toStringAsFixed(2)}', detail: [p.date, p.description].where((t) => t.isNotEmpty).join(' · '), trailing: p.status.isEmpty ? null : StatusBadge.fromStatus(p.status)),
        const SizedBox(height: 8),
        _portal(context, ref, d, state.actionBusy),
      ],
    ]);
  }

  /// Seldom needed on the phone, so folded.
  Widget _portal(BuildContext context, WidgetRef ref, CustomerDetail d, bool busy) {
    final status = d.customer.portalStatus, email = d.customer.email;
    // Same rules as AJOps web (CustomerActions.tsx): onboarding emails for the services bought, account
    // emails only while the portal is on.
    final live = d.services.where((s) => !RegExp(r'cancel|expired|ended', caseSensitive: false).hasMatch(s.status)).map((s) => s.name).toList();
    bool has(String pattern) => live.any((n) => RegExp(pattern, caseSensitive: false).hasMatch(n));
    final vo = has('virtual office');
    final ra = registeredAgent && has('registered agent');
    // LLC Setup is a one-time purchase, not a subscription.
    final bought = d.oneTimeServices.where((s) => !RegExp(r'cancel|refund|fail|void', caseSensitive: false).hasMatch(s.status)).map((s) => s.name);
    final llc = registeredAgent && [...live, ...bought].any((n) => RegExp(r'(llc|entity) setup|new entity|llc formation', caseSensitive: false).hasMatch(n));
    ListTile item(IconData icon, String label, String action, {String? question, Map<String, String>? extra}) => ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          enabled: !busy,
          leading: Icon(icon, size: 20),
          title: Text(label),
          onTap: () => _run(context, ref, action, question, extra: extra),
        );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      title: Row(children: [
        const Text('Portal and emails', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(width: 8),
        if (busy) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) else Text(portalLabel(status), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ]),
      children: [
        if (ra)
          item(Icons.verified_user_outlined, 'Send RA authorization', 'send_ra_authorization',
              question: 'Email the Registered Agent authorization to $email?',
              // {company} in the authorization email is the filing entity, not the contact person.
              extra: {'company': d.businessName.isNotEmpty ? d.businessName : customer.displayName}),
        if (ra) item(Icons.assignment_outlined, 'Onboard Registered Agent', 'send_ra_onboarding', question: 'Email the Registered Agent questions link to $email?'),
        if (llc) item(Icons.business_outlined, 'LLC Setup Appointment', 'send_llc_onboarding', question: 'Email the LLC Setup appointment link to $email?'),
        if (vo) item(Icons.markunread_mailbox_outlined, 'Onboard Virtual Office', 'send_vo_onboarding', question: 'Email the Virtual Office onboarding link to $email?'),
        if (status == 'active') ...[
          item(Icons.waving_hand_outlined, 'Send welcome', 'send_welcome', question: 'Email the welcome message to $email?'),
          item(Icons.password_rounded, 'Send password reset', 'reset_password', question: 'Email a password reset link to $email?'),
        ],
        if (status == 'archived')
          item(Icons.restore_rounded, 'Restore customer', 'restore')
        else if (status == 'active')
          item(Icons.lock_outline_rounded, 'Turn portal off', 'disable', question: 'Turn off portal access for ${customer.displayName}?')
        else
          item(Icons.lock_open_rounded, 'Turn portal on', 'enable'),
      ],
    );
  }
}

String portalLabel(String status) => switch (status) {
      'active' => 'Portal on',
      'disabled' => 'Portal off',
      'archived' => 'Archived',
      _ => 'No portal login',
    };

class _Line extends StatelessWidget {
  final String title;
  final String detail;
  final Widget? trailing;
  const _Line({required this.title, required this.detail, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (detail.isNotEmpty) Text(detail, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ]),
          ),
          if (trailing != null) Padding(padding: const EdgeInsets.only(left: 8), child: trailing),
        ]),
      );
}
