import '../../../core/widgets/site_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/models/ops_summary_model.dart';
import '../../../core/widgets/aj_card.dart';
import '../../../core/widgets/error_state.dart';
import '../../../core/widgets/loading_indicator.dart';
import '../../../core/providers/modules_provider.dart';
import '../../../core/services/inspection_queue.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/dashboard_provider.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(dashboardProvider);

    return Scaffold(
      appBar: AppBar(
        title: const AjAppBarTitle('Dashboard'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout_rounded),
            tooltip: 'Sign out',
            onPressed: () => ref.read(authProvider.notifier).logout(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(dashboardProvider);
          ref.invalidate(countsProvider);
        },
        child: summary.when(
          loading: () => const AjLoadingIndicator(),
          error: (e, _) => ErrorState(
            message: e.toString(),
            onRetry: () => ref.invalidate(dashboardProvider),
          ),
          data: (data) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const _InspectButton(),
              // Every menu destination gets a tile now — no more hide-if-zero. Ordering does the
              // work instead: tiles with a pending count sort to the top (highest count first),
              // then everything else keeps a fixed, sensible order. No "Recent" section label —
              // it's one continuous grid, the sort is the only signal.
              _DashboardTiles(data: data),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tile {
  final String label;
  final IconData icon;
  final Color color;
  final String? route; // null = no dedicated screen exists for this yet (e.g. Open Tasks)
  final int pending; // 0 = no live count available for this destination
  final int order; // fallback ordering among tiles that all have pending == 0
  final bool alert; // red, and first, while something is pending
  final bool push; // opens over the dashboard, with a back button

  const _Tile({
    required this.label,
    required this.icon,
    required this.color,
    required this.route,
    required this.pending,
    required this.order,
    this.alert = false,
    this.push = false,
  });
}

/// Big "Start inspection" button, only on sites with the HOA module.
class _InspectButton extends ConsumerWidget {
  const _InspectButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final modules = ref.watch(modulesProvider).value;
    if (modules == null || !modules.contains('communities')) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: ListenableBuilder(
        listenable: InspectionQueue.instance,
        builder: (context, _) {
          final w = InspectionQueue.instance.waiting;
          final f = InspectionQueue.instance.failed;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
              onPressed: () => context.push('/inspect'),
              icon: const Icon(Icons.photo_camera_rounded),
              label: const Text('Start inspection', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            if (w > 0 || f > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  [if (w > 0) '$w finding${w == 1 ? '' : 's'} uploading', if (f > 0) '$f failed'].join(' · '),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: f > 0 ? Colors.red : null),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

class _DashboardTiles extends ConsumerWidget {
  final OpsSummaryModel data;
  const _DashboardTiles({required this.data});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final modules = ref.watch(modulesProvider).value;
    final counts = ref.watch(countsProvider).value ?? const <String, int>{};
    final hoa = modules != null && modules.contains('communities');
    // HOA sites split Requests into the two kinds of work they actually do.
    final tiles = [
      if (hoa) ...[
        _Tile(label: 'Violations', icon: Icons.report_gmailerrorred_rounded, color: Colors.red, route: '/requests?type=hoa_violation&title=Violations', pending: counts['violations'] ?? 0, order: 0),
        _Tile(label: 'Work Orders', icon: Icons.build_circle_outlined, color: Colors.orange, route: '/requests?type=hoa_work_order_invoice&title=Work%20Orders', pending: counts['work-orders'] ?? 0, order: 1),
        _Tile(label: 'Communities', icon: Icons.apartment_rounded, color: Colors.deepPurple, route: '/communities', pending: 0, order: 5, push: true),
      ] else
        _Tile(label: 'Requests', icon: Icons.support_agent_rounded, color: Colors.orange, route: '/requests', pending: data.serviceRequestsNeedsAction, order: 0),
      // Active (still in the pipeline, not won/lost) — not a read/unread count, which isn't
      // something actually tracked here. Always shown regardless of the count, unlike the others.
      _Tile(label: 'Leads', icon: Icons.person_search_rounded, color: Colors.green, route: '/leads', pending: data.leadsActive, order: 2),
      _Tile(label: 'Live Chat', icon: Icons.chat_bubble_outline_rounded, color: Colors.teal, route: '/live-chat', pending: data.chatUnread, order: 3),
      // No live count available from /ops/summary for these — fixed fallback order below.
      if (!hoa) _Tile(label: 'Customers', icon: Icons.people_alt_rounded, color: Colors.blue, route: '/customers', pending: 0, order: 4),
      // Pipeline (Gmail + Zoho intake): pending count comes from /ops/counts; only on sites that offer it.
      if (modules == null || modules.contains('gmail-intake'))
        _Tile(label: 'Pipeline', icon: Icons.move_to_inbox_rounded, color: Colors.deepOrange, route: '/pipeline', pending: counts['gmail-intake'] ?? 0, order: 6),
      // Postal Mail (AJCore-RA module): shown only on sites that offer it.
      if (modules == null || modules.contains('mail'))
        _Tile(label: 'Postal Mail', icon: Icons.markunread_mailbox_outlined, color: Colors.brown, route: '/mail', pending: counts['mail'] ?? 0, order: 7),
      _Tile(label: 'AJPhone', icon: Icons.phone_in_talk_rounded, color: Colors.indigo, route: '/ajphone', pending: 0, order: 9),
      // Rentec work orders + invoice workflow (OPEN → UNPAID → PAID): AJCore-RA sites only, a direct tile (no Rentec menu).
      if (!hoa && modules != null && modules.contains('rentec'))
        _Tile(label: 'Work Orders', icon: Icons.build_circle_outlined, color: Colors.orange, route: '/work-orders', pending: 0, order: 1),
      if (!hoa && modules != null) ...[
        // Residential leases within 60 days of their end and suites within 90, or past it.
        if (modules.contains('leases'))
          _Tile(label: 'Leases ending', icon: Icons.event_busy_rounded, color: Colors.red, route: '/leases', pending: counts['leases'] ?? 0, order: 1, alert: true, push: true),
        if (modules.contains('rentec'))
          _Tile(label: 'Tenants', icon: Icons.home_work_rounded, color: Colors.deepPurple, route: '/tenants', pending: 0, order: 1, push: true),
        if (modules.contains('cmra'))
          _Tile(label: 'CMRA', icon: Icons.markunread_mailbox_rounded, color: Colors.blueGrey, route: '/cmra', pending: counts['cmra'] ?? 0, order: 8, push: true),
        if (modules.contains('guest-log'))
          _Tile(label: 'Guest Log', icon: Icons.badge_outlined, color: Colors.cyan, route: '/guest-log', pending: 0, order: 8, push: true),
        if (modules.contains('reservations'))
          _Tile(label: 'Reservations', icon: Icons.event_available_rounded, color: Colors.teal, route: '/reservations', pending: 0, order: 8, push: true),
      ],
    ];

    // Compound sort, not relying on List.sort's stability: pending-bearing tiles first (highest
    // count first), then the rest in their fixed fallback order.
    tiles.sort((a, b) {
      final first = a.alert && a.pending > 0;
      if (first != (b.alert && b.pending > 0)) return first ? -1 : 1;
      if ((a.pending > 0) != (b.pending > 0)) return a.pending > 0 ? -1 : 1;
      if (a.pending != b.pending) return b.pending.compareTo(a.pending);
      return a.order.compareTo(b.order);
    });

    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 1.0,
      children: tiles.map((t) {
        return AjStatCard(
          label: t.label,
          value: t.pending > 0 || t.label == 'Leads' ? '${t.pending}' : '',
          icon: t.icon,
          accentColor: t.color,
          alert: t.alert && t.pending > 0,
          onTap: t.route == null ? null : () => (t.push ? context.push(t.route!) : context.go(t.route!)),
        );
      }).toList(),
    );
  }
}
