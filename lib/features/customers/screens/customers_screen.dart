import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/customer_model.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/error_state.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../../../core/widgets/site_chip.dart';
import '../../../core/widgets/tab_widgets.dart';
import '../providers/customers_provider.dart';
import 'customer_sheet.dart';

class CustomersScreen extends ConsumerStatefulWidget {
  const CustomersScreen({super.key});

  @override
  ConsumerState<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends ConsumerState<CustomersScreen> {
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(customersProvider);
    final notifier = ref.read(customersProvider.notifier);
    final visible = state.visible;

    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Customers')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: Row(children: [
            Expanded(child: TabSearchField(controller: _searchCtrl, hint: 'Name, phone, email, PMB…', onChanged: () => notifier.setSearch(_searchCtrl.text))),
            if (state.showPartners)
              PopupMenuButton<String>(
                tooltip: 'Partner',
                icon: Badge(isLabelVisible: state.partnerFilter.isNotEmpty, child: const Icon(Icons.handshake_outlined)),
                initialValue: state.partnerFilter,
                onSelected: notifier.setPartnerFilter,
                itemBuilder: (_) => [
                  for (final p in [(key: '', name: 'All partners'), ...state.partners]) PopupMenuItem(value: p.key, child: Text('${p.name}  ${state.partnerCount(p.key)}')),
                ],
              ),
          ]),
        ),
        // A search looks through every customer, so the filters rest meanwhile.
        ChipRow(
          selected: state.search.trim().isEmpty ? state.serviceFilter : '',
          onSelect: (key) {
            _searchCtrl.clear();
            notifier.setSearch('');
            notifier.setServiceFilter(key);
          },
          options: [
            for (final f in serviceFilters)
              if ((state.showSubscriptionTypes || !const {'ra', 'vo', 'none'}.contains(f.$1)) && (state.serviceCount(f.$1) > 0 || f.$1 == 'all' || f.$1 == state.serviceFilter))
                ChipOption(f.$1, f.$2, count: state.serviceCount(f.$1)),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: state.loading && state.customers.isEmpty
              ? const AjLoadingIndicator()
              : state.error != null && state.customers.isEmpty
                  ? ErrorState(message: state.error!, onRetry: notifier.load)
                  : RefreshIndicator(
                      onRefresh: () async {
                        await notifier.load();
                        final problem = ref.read(customersProvider).error;
                        if (problem != null && context.mounted) toast(context, problem);
                      },
                      child: visible.isEmpty
                          ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.people_outline_rounded, title: 'No customers here')])
                          : ListView.separated(
                              physics: const AlwaysScrollableScrollPhysics(),
                              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(12, 2, 12, 28),
                              itemCount: visible.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (context, i) => _CustomerCard(
                                customer: visible[i],
                                onTap: () => showDetailSheet<void>(
                                  context,
                                  (_, scroll) => CustomerSheet(customer: visible[i], scroll: scroll, registeredAgent: state.showSubscriptionTypes),
                                  size: 0.85,
                                ),
                              ),
                            ),
                    ),
        ),
      ]),
    );
  }
}

class _CustomerCard extends StatelessWidget {
  final Customer customer;
  final VoidCallback onTap;
  const _CustomerCard({required this.customer, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = customer;
    final scheme = Theme.of(context).colorScheme;
    final digits = c.phone.replaceAll(RegExp(r'\D'), '');
    // The name that is not already the title: the person behind a company, or the company of a person.
    final other = [c.businessName, c.individualName].firstWhere((n) => n.isNotEmpty && n.toLowerCase() != c.displayName.toLowerCase(), orElse: () => '');
    final line = [other, if (c.phone.isNotEmpty) c.phone else if (c.email != c.displayName) c.email].where((t) => t.isNotEmpty).join(' · ');
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.displayName, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                if (line.isNotEmpty) Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                if (c.serviceTypes.isNotEmpty || c.pmb.isNotEmpty || const {'disabled', 'archived'}.contains(c.portalStatus))
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(spacing: 5, runSpacing: 4, children: [
                      if (c.pmb.isNotEmpty) Pill('PMB ${c.pmb.replaceFirst(RegExp(r'^\s*pmb[\s#:.-]*', caseSensitive: false), '')}', scheme.primary),
                      for (final s in c.serviceTypes) Pill(s, Colors.blue.shade700),
                      // Portal on, or no login at all, is the normal case and only adds noise.
                      if (const {'disabled', 'archived'}.contains(c.portalStatus)) Pill(portalLabel(c.portalStatus), Colors.orange.shade800),
                    ]),
                  ),
              ]),
            ),
            if (digits.length >= 7) ...[
              IconButton(tooltip: 'Call', visualDensity: VisualDensity.compact, icon: Icon(Icons.call_rounded, color: scheme.primary), onPressed: () => openUrl(context, Uri(scheme: 'tel', path: digits))),
              IconButton(tooltip: 'Text', visualDensity: VisualDensity.compact, icon: Icon(Icons.sms_rounded, color: scheme.primary), onPressed: () => showTextSheet(context, name: c.displayName, phone: c.phone)),
            ] else if (c.email.contains('@'))
              IconButton(tooltip: 'Email', visualDensity: VisualDensity.compact, icon: Icon(Icons.mail_rounded, color: scheme.primary), onPressed: () => openUrl(context, Uri(scheme: 'mailto', path: c.email))),
          ]),
        ),
      ),
    );
  }
}
