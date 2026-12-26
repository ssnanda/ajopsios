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
    // The tiles depend on the site's modules and counts too: wait for all three, so the grid shows
    // once, complete, instead of 7 tiles that then grow to 13 and reshuffle.
    final modules = ref.watch(modulesProvider);
    final counts = ref.watch(countsProvider);
    final waiting = (modules.isLoading && !modules.hasValue) || (counts.isLoading && !counts.hasValue);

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
          skipLoadingOnRefresh: true,
          error: (e, _) => ErrorState(
            message: e.toString(),
            onRetry: () => ref.invalidate(dashboardProvider),
          ),
          data: (data) => waiting ? const AjLoadingIndicator() : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const _InspectButton(),
              // Fixed sections, fixed places: a count shows on its tile and never moves it, so the
              // grid looks the same every time it opens.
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
  final int section; // _sections index
  final bool alert; // red, and first, while something is pending
  final bool push; // opens over the dashboard, with a back button

  const _Tile({
    required this.label,
    required this.icon,
    required this.color,
    required this.route,
    required this.pending,
    required this.section,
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

/// Incoming work, the rentals, the office: in this order, tiles in the order listed.
const _sections = ['Incoming', 'Rentals', 'Office'];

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
      // Incoming: what people sent that waits on us.
      if (hoa) ...[
        _Tile(label: 'Violations', icon: Icons.report_gmailerrorred_rounded, color: Colors.red, route: '/requests?type=hoa_violation&title=Violations', pending: counts['violations'] ?? 0, section: 0),
        _Tile(label: 'Work Orders', icon: Icons.build_circle_outlined, color: Colors.orange, route: '/requests?type=hoa_work_order_invoice&title=Work%20Orders', pending: counts['work-orders'] ?? 0, section: 0),
      ] else
        _Tile(label: 'Requests', icon: Icons.support_agent_rounded, color: Colors.orange, route: '/requests', pending: data.serviceRequestsNeedsAction, section: 0),
      // Active leads (still in the pipeline, not won/lost); always shows its number.
      _Tile(label: 'Leads', icon: Icons.person_search_rounded, color: Colors.green, route: '/leads', pending: data.leadsActive, section: 0),
      _Tile(label: 'Live Chat', icon: Icons.chat_bubble_outline_rounded, color: Colors.teal, route: '/live-chat', pending: data.chatUnread, section: 0),
      if (modules == null || modules.contains('gmail-intake'))
        _Tile(label: 'Pipeline', icon: Icons.move_to_inbox_rounded, color: Colors.deepOrange, route: '/pipeline', pending: counts['gmail-intake'] ?? 0, section: 0),
      if (modules == null || modules.contains('mail'))
        _Tile(label: 'Postal Mail', icon: Icons.markunread_mailbox_outlined, color: Colors.brown, route: '/mail', pending: counts['mail'] ?? 0, section: 0),
      // Rentals (AJCore-RA sites): leases within 60 days of their end (suites 90), tenants, Rentec work orders.
      if (!hoa && modules != null) ...[
        if (modules.contains('leases'))
          _Tile(label: 'Leases ending', icon: Icons.event_busy_rounded, color: Colors.red, route: '/leases', pending: counts['leases'] ?? 0, section: 1, alert: true, push: true),
        if (modules.contains('rentec')) ...[
          _Tile(label: 'Tenants', icon: Icons.home_work_rounded, color: Colors.deepPurple, route: '/tenants', pending: 0, section: 1, push: true),
          _Tile(label: 'Work Orders', icon: Icons.build_circle_outlined, color: Colors.orange, route: '/work-orders', pending: 0, section: 1),
        ],
      ],
      if (hoa) _Tile(label: 'Communities', icon: Icons.apartment_rounded, color: Colors.deepPurple, route: '/communities', pending: 0, section: 1, push: true),
      // Office: walk-ins, mailboxes, rooms, people, the phone.
      if (!hoa && modules != null) ...[
        if (modules.contains('cmra'))
          _Tile(label: 'CMRA', icon: Icons.markunread_mailbox_rounded, color: Colors.blueGrey, route: '/cmra', pending: counts['cmra'] ?? 0, section: 2, push: true),
        if (modules.contains('guest-log'))
          _Tile(label: 'Guest Log', icon: Icons.badge_outlined, color: Colors.cyan, route: '/guest-log', pending: 0, section: 2, push: true),
        if (modules.contains('reservations'))
          _Tile(label: 'Reservations', icon: Icons.event_available_rounded, color: Colors.teal, route: '/reservations', pending: 0, section: 2, push: true),
      ],
      if (!hoa) _Tile(label: 'Customers', icon: Icons.people_alt_rounded, color: Colors.blue, route: '/customers', pending: 0, section: 2),
      _Tile(label: 'AJPhone', icon: Icons.phone_in_talk_rounded, color: Colors.indigo, route: '/ajphone', pending: 0, section: 2),
    ];

    Widget grid(List<_Tile> list) => GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.15,
          children: list.map((t) {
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
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _sections.length; i++)
          if (tiles.any((t) => t.section == i)) ...[
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 18, bottom: 8, left: 2),
              child: Text(_sections[i].toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, letterSpacing: 0.8, fontWeight: FontWeight.w600)),
            ),
            grid(tiles.where((t) => t.section == i).toList()),
          ],
      ],
    );
  }
}
