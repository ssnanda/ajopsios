import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/error_state.dart';
import '../../core/widgets/loading_indicator.dart';
import '../../core/widgets/site_chip.dart';
import 'new_work_order_sheet.dart';
import 'post_invoice_sheet.dart';
import 'rentec_api.dart';
import 'work_orders_provider.dart';

/// Rentec work orders with the AJOps invoice workflow (OPEN → UNPAID → PAID), like AJOps' Rentec → Work Orders.
/// Each card shows the next step: Attach/Post, Pay + Mark Paid, or Close WO (the last two open Rentec).
class WorkOrdersScreen extends ConsumerStatefulWidget {
  const WorkOrdersScreen({super.key});

  @override
  ConsumerState<WorkOrdersScreen> createState() => _WorkOrdersScreenState();
}

class _WorkOrdersScreenState extends ConsumerState<WorkOrdersScreen> with WidgetsBindingObserver {
  final _searchCtrl = TextEditingController();
  int? _uploading;
  // Set when Mark Paid / Close WO opened Rentec: on return to the app, re-read Rentec once so the change shows.
  bool _refreshOnResume = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Loads on every open; the spinner shows only when there is no list yet.
    Future.microtask(() => ref.read(workOrdersProvider.notifier).load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _refreshOnResume) {
      _refreshOnResume = false;
      ref.read(workOrdersProvider.notifier).load(refresh: true);
    }
  }

  void _openRentec(String url) {
    if (url.isEmpty) return;
    _refreshOnResume = true;
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void _toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// Attaches the vendor's invoice to the work order in Rentec, renamed like AJOps.
  Future<void> _attach(WorkOrder w) async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'heic']);
    final picked = files.where((f) => f.path != null).toList();
    if (picked.isEmpty || !mounted) return;
    setState(() => _uploading = w.workorderId);
    try {
      final today = DateTime.now().toIso8601String().substring(0, 10);
      for (var i = 0; i < picked.length; i++) {
        await RentecApi.instance.upload(
          account: w.account,
          path: picked[i].path!,
          fileName: invoiceFileName(picked[i].name, property: '${w.propertyId}', ref: 'WO${w.number}', date: today, amount: w.cost > 0 ? '${w.cost}' : '', memo: w.issue, index: i),
          workorderId: w.workorderId,
        );
      }
      if (!mounted) return;
      _toast('Attached to WO #${w.number}.');
      await ref.read(workOrdersProvider.notifier).load(refresh: true);
    } catch (e) {
      if (mounted) _toast(friendlyError(e));
    } finally {
      if (mounted) setState(() => _uploading = null);
    }
  }

  Future<void> _create() async {
    final number = await showModalBottomSheet<String>(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => const NewWorkOrderSheet());
    if (number != null && mounted) {
      _toast(number.isEmpty ? 'Work order created.' : 'Work order #$number created.');
      await ref.read(workOrdersProvider.notifier).load(refresh: true);
    }
  }

  Future<void> _post(WorkOrder w) async {
    final posted = await showModalBottomSheet<bool>(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => PostInvoiceSheet(workOrder: w));
    if (posted == true && mounted) {
      _toast('Invoice posted for WO #${w.number}.');
      await ref.read(workOrdersProvider.notifier).load(refresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(workOrdersProvider);
    final notifier = ref.read(workOrdersProvider.notifier);
    final shown = state.shown;

    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Work Orders')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _create, icon: const Icon(Icons.add_rounded), label: const Text('New')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: 'Search #, property, tenant, issue…',
                prefixIcon: const Icon(Icons.search_rounded),
                isDense: true,
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(icon: const Icon(Icons.clear_rounded), onPressed: () { _searchCtrl.clear(); notifier.setSearch(''); setState(() {}); }),
              ),
              onChanged: (v) { notifier.setSearch(v); setState(() {}); },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                for (final v in const [(key: 'open', label: 'Open'), (key: 'pay', label: 'Needs payment'), (key: 'all', label: 'All')])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('${v.label} ${state.count(v.key)}'),
                      selected: state.view == v.key,
                      onSelected: (_) => notifier.setView(v.key),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: state.loading
                ? const AjLoadingIndicator()
                : state.error != null
                    ? ErrorState(message: state.error!, onRetry: notifier.load)
                    : shown.isEmpty
                        ? const EmptyState(icon: Icons.build_circle_outlined, title: 'No work orders', subtitle: 'Nothing matches the current filters.')
                        : RefreshIndicator(
                            onRefresh: () => notifier.load(refresh: true),
                            child: ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                              itemCount: shown.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 6),
                              itemBuilder: (context, i) {
                                final w = shown[i];
                                return _WorkOrderCard(
                                  w: w,
                                  shaded: i.isOdd,
                                  uploading: _uploading == w.workorderId,
                                  onTap: () => showModalBottomSheet(context: context, isScrollControlled: true, useSafeArea: true, builder: (_) => _WorkOrderDetail(w: w)),
                                  onAttach: () => _attach(w),
                                  onPost: () => _post(w),
                                  onOpenRentec: _openRentec,
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

Color _woColor(String code) => switch (code) {
      'UNPD' => Colors.amber.shade800,
      'PAID' => Colors.green,
      _ => Colors.grey,
    };

Color _statusColor(String status) => switch (status) {
      'OpenU' => Colors.red,
      'OpenA' => Colors.amber.shade800,
      'Parts' => Colors.orange,
      'Work' => Colors.blue,
      'Finalized' => Colors.green,
      _ => Colors.grey,
    };

class _Pill extends StatelessWidget {
  final String text;
  final Color color;
  final String? tooltip;
  const _Pill(this.text, this.color, {this.tooltip});

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
    );
    return tooltip == null ? pill : Tooltip(message: tooltip!, child: pill);
  }
}

String _money(double v) => '\$${v.toStringAsFixed(2)}';

class _WorkOrderCard extends StatelessWidget {
  final WorkOrder w;
  final bool shaded;
  final bool uploading;
  final VoidCallback onTap;
  final VoidCallback onAttach;
  final VoidCallback onPost;
  final void Function(String url) onOpenRentec;
  const _WorkOrderCard({required this.w, required this.shaded, required this.uploading, required this.onTap, required this.onAttach, required this.onPost, required this.onOpenRentec});

  @override
  Widget build(BuildContext context) {
    final st = kWoStatusCodes[w.status];
    final small = TextStyle(fontSize: 12, color: Colors.grey.shade600);
    return Material(
      color: shaded ? Colors.blueGrey.withValues(alpha: 0.06) : Theme.of(context).cardColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _Pill((kWoWorkflow[w.woStatus]?.label ?? w.woStatus) + (w.expense != null ? ' ${_money(w.expenseAmount)}' : ''), _woColor(w.woStatus), tooltip: kWoWorkflow[w.woStatus]?.hint),
                  const SizedBox(width: 6),
                  Text('#${w.number}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 6),
                  _Pill(st?.code ?? w.status, _statusColor(w.status), tooltip: st?.label),
                  const Spacer(),
                  Text(w.received, style: small),
                ],
              ),
              const SizedBox(height: 4),
              Text(w.propertyRenter.isEmpty ? '—' : w.propertyRenter, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(w.issue, maxLines: 1, overflow: TextOverflow.ellipsis),
              Row(
                children: [
                  Expanded(child: Text(w.assignedTo.isEmpty ? 'Unassigned' : w.assignedTo, maxLines: 1, overflow: TextOverflow.ellipsis, style: small)),
                  // Next step. Unpaid: Pay (vendor's link) + Mark Paid, or "Pay & Mark Paid" with no link.
                  // Paid but not Closed: Close WO. Both open Rentec (its API cannot edit expenses or work orders).
                  if (w.woStatus == 'UNPD' && w.payUrl.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: Colors.green.shade700),
                      onPressed: () => launchUrl(Uri.parse(w.payUrl), mode: LaunchMode.externalApplication),
                      child: const Text('Pay ↗'),
                    ),
                  if (w.woStatus == 'UNPD' && w.transactionUrl.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: () => onOpenRentec(w.transactionUrl),
                      child: Text(w.payUrl.isNotEmpty ? 'Mark Paid ↗' : 'Pay & Mark Paid ↗'),
                    ),
                  if (w.woStatus == 'PAID' && !w.isClosed)
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: () => onOpenRentec(w.workOrderUrl),
                      child: const Text('Close WO ↗'),
                    ),
                  if (w.canPost) ...[
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: uploading ? null : onAttach,
                      child: Text(uploading ? 'Uploading…' : 'Attach${w.filesCount > 0 ? ' (${w.filesCount})' : ''}'),
                    ),
                    TextButton(style: TextButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: onPost, child: const Text('Post')),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every detail of one work order, its notes and its posted invoice.
class _WorkOrderDetail extends StatelessWidget {
  final WorkOrder w;
  const _WorkOrderDetail({required this.w});

  @override
  Widget build(BuildContext context) {
    final st = kWoStatusCodes[w.status];
    final e = w.expense;
    Widget row(String label, String value) => value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 96, child: Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade600, fontWeight: FontWeight.w600))),
              Expanded(child: SelectableText(value)),
            ]),
          );
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Row(children: [
            Text('WO #${w.number}', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(width: 8),
            _Pill(kWoWorkflow[w.woStatus]?.label ?? w.woStatus, _woColor(w.woStatus), tooltip: kWoWorkflow[w.woStatus]?.hint),
            const SizedBox(width: 6),
            _Pill(st?.code ?? w.status, _statusColor(w.status), tooltip: st?.label),
          ]),
          const SizedBox(height: 8),
          row('Account', w.accountLabel),
          row('Status', st?.label ?? w.status),
          row('Workflow', kWoWorkflow[w.woStatus]?.hint ?? w.woStatus),
          row('Property', w.address),
          row('Tenant', w.renter),
          row('Issue', w.issue),
          row('Details', w.details),
          row('Assigned to', w.assignedTo),
          row('Received', w.received),
          row('Cost', w.cost > 0 ? _money(w.cost) : ''),
          row('Files', w.filesCount > 0 ? '${w.filesCount}' : ''),
          if (e != null) ...[
            const Divider(),
            Text('Invoice', style: Theme.of(context).textTheme.titleSmall),
            row('Amount', _money(w.expenseAmount)),
            row('Date', '${e['date'] ?? ''}'),
            row('Bank', '${e['bank'] ?? ''}'),
            row('Memo', '${e['memo'] ?? ''}'),
            row('Rentec ID', '${e['transaction_id'] ?? ''}'),
            if (w.payUrl.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: () => launchUrl(Uri.parse(w.payUrl), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('Pay'),
                ),
              ),
          ],
          if (w.notes.isNotEmpty) ...[
            const Divider(),
            Text('Notes', style: Theme.of(context).textTheme.titleSmall),
            for (final n in w.notes) row(n.date + (n.private ? ' · private' : ''), n.text),
          ],
        ],
      ),
    );
  }
}
