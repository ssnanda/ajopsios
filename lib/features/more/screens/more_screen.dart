import '../../../core/widgets/site_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/config/site_url.dart';
import '../../../core/providers/modules_provider.dart';
import '../../../core/storage/secure_storage.dart';
import '../../auth/providers/auth_provider.dart';
import '../widgets/sync_all_tile.dart';

class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  // Grouped like the AJOps sidebar. module = the route key the site must offer (null = always shown).
  static const List<({String title, List<({String label, IconData icon, String path, String? module})> items})> _sections = [
    (
      title: 'Sales',
      items: [
        (label: 'Customers', icon: Icons.people_alt_rounded, path: '/customers', module: 'customers'),
        (label: 'Leads', icon: Icons.person_search_rounded, path: '/leads', module: 'leads'),
        (label: 'AJPhone', icon: Icons.phone_in_talk_rounded, path: '/ajphone', module: 'ajphone'),
      ],
    ),
    (
      title: 'Property',
      items: [
        (label: 'Start inspection', icon: Icons.fact_check_rounded, path: '/inspect', module: 'communities'),
        (label: 'Communities', icon: Icons.apartment_rounded, path: '/communities', module: 'communities'),
        (label: 'Tenants', icon: Icons.home_work_rounded, path: '/tenants', module: 'rentec'),
        (label: 'Leases', icon: Icons.event_busy_rounded, path: '/leases', module: 'leases'),
        (label: 'Work Orders', icon: Icons.build_circle_outlined, path: '/work-orders', module: 'rentec'),
        (label: 'CMRA', icon: Icons.markunread_mailbox_rounded, path: '/cmra', module: 'cmra'),
        (label: 'Guest Log', icon: Icons.badge_outlined, path: '/guest-log', module: 'guest-log'),
        (label: 'Reservations', icon: Icons.event_available_rounded, path: '/reservations', module: 'reservations'),
      ],
    ),
    (
      title: 'Inbox',
      items: [
        (label: 'Pipeline', icon: Icons.move_to_inbox_rounded, path: '/pipeline', module: 'gmail-intake'),
        (label: 'Postal Mail', icon: Icons.markunread_mailbox_outlined, path: '/mail', module: 'mail'),
      ],
    ),
    (
      title: 'Admin',
      items: [
        (label: 'Email Log', icon: Icons.mark_email_read_outlined, path: '/email-log', module: 'emails'),
        (label: 'Settings', icon: Icons.settings_outlined, path: '/settings', module: 'settings'),
        (label: 'About', icon: Icons.info_outline_rounded, path: '/about', module: null),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final modulesAsync = ref.watch(modulesProvider);
    final modules = modulesAsync.value;
    // While the site's module list is loading, show only always-on items (no flash of Mail, Pipeline…);
    // if it can't be loaded or the site is older AJCore without it, show everything.
    final loading = modulesAsync.isLoading;
    // HOA sites: communities replace customers.
    final hoa = modules != null && modules.contains('communities');
    // These need AJCore-RA: not offered on a site that does not say what it has.
    const raOnly = {'rentec', 'leases', 'cmra', 'guest-log'};
    const notHoa = {'/customers', '/reservations'};
    bool offered(({String label, IconData icon, String path, String? module}) i) =>
        (!hoa || !notHoa.contains(i.path)) && (i.module == null || (!loading && (modules == null ? !raOnly.contains(i.module) : modules.contains(i.module))));

    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('More')),
      body: ListView(
        children: [
          const _SitesSection(),
          const Divider(height: 1),
          const SyncAllTile(),
          const Divider(height: 1),
          for (final section in _sections)
            if (section.items.any(offered)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
                child: Text(section.title, style: Theme.of(context).textTheme.labelLarge),
              ),
              for (final item in section.items.where(offered))
                ListTile(
                  dense: true,
                  leading: Icon(item.icon),
                  title: Text(item.label, style: const TextStyle(fontSize: 15)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => context.push(item.path),
                ),
              const Divider(height: 1),
            ],
        ],
      ),
    );
  }
}

/// Saved site logins: tap to switch, or sign in to another site.
class _SitesSection extends ConsumerWidget {
  const _SitesSection();

  Future<(List<SavedAccount>, String?)> _load() async =>
      (await SecureStorage.instance.getSavedAccounts(), await SecureStorage.instance.getSiteUrl());

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<(List<SavedAccount>, String?)>(
      future: _load(),
      builder: (context, snap) {
        final accounts = snap.data?.$1 ?? const <SavedAccount>[];
        final active = snap.data?.$2;
        final sites = accounts.where((a) => a.siteUrl.isNotEmpty).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text('Sites', style: Theme.of(context).textTheme.labelLarge),
            ),
            for (final a in sites)
              ListTile(
                leading: Icon(a.siteUrl == active ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded),
                title: Text(siteHost(a.siteUrl)),
                subtitle: Text(a.displayName.isNotEmpty ? a.displayName : a.username),
                onTap: a.siteUrl == active
                    ? null
                    : () async {
                        final ok = await ref.read(authProvider.notifier).switchToAccount(a.id);
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Session expired. Sign in again.')),
                          );
                        }
                      },
              ),
            ListTile(
              leading: const Icon(Icons.add_rounded),
              title: const Text('Add another site'),
              subtitle: const Text('Signs out of this one; it stays in the list'),
              onTap: () => ref.read(authProvider.notifier).logout(),
            ),
          ],
        );
      },
    );
  }
}
