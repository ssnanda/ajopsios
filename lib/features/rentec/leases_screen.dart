import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/providers/modules_provider.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/site_chip.dart';
import '../../core/widgets/tab_widgets.dart';
import 'rentec_property_api.dart';

/// Kept alive, so reopening the tab shows the last list at once. A site switch starts over (SiteScope).
final leasesProvider = FutureProvider<LeaseList>((ref) => RentecPropertyApi.instance.leases());

/// Leases ending soon, like AJOps' /leases. Rentec's API cannot change a lease, so "Update lease" opens Rentec.
class LeasesScreen extends ConsumerStatefulWidget {
  const LeasesScreen({super.key});

  @override
  ConsumerState<LeasesScreen> createState() => _LeasesScreenState();
}

class _LeasesScreenState extends ConsumerState<LeasesScreen> with WidgetsBindingObserver {
  final _search = TextEditingController();
  String _kind = 'all';
  String _view = 'due';

  /// Account of a lease opened in Rentec: on return it is read again, so the new end date shows.
  String? _opened;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() => ref.invalidate(leasesProvider));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final account = _opened;
    if (state == AppLifecycleState.resumed && account != null) {
      _opened = null;
      _refresh(account: account);
    }
  }

  Future<void> _refresh({String? account}) async {
    try {
      await RentecPropertyApi.instance.sync(account == null ? const ['tenants', 'properties', 'leases'] : const ['leases'], account: account);
    } catch (e) {
      if (mounted) toast(context, 'Rentec sync: ${friendlyError(e)}');
    }
    if (!mounted) return;
    ref.invalidate(countsProvider);
    try {
      ref.invalidate(leasesProvider);
      await ref.read(leasesProvider.future);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Leases')),
      body: AsyncBody(value: ref.watch(leasesProvider), onRetry: () => ref.invalidate(leasesProvider), builder: _list),
    );
  }

  Widget _list(LeaseList data) {
    bool ofKind(Lease l, String kind) => kind == 'all' || l.residential == (kind == 'residential');
    int due(String kind) => data.leases.where((l) => ofKind(l, kind) && l.isDue).length;
    final inKind = data.leases.where((l) => ofKind(l, _kind)).toList();
    final q = _search.text.trim().toLowerCase();
    final shown = inKind.where((l) {
      if (q.isNotEmpty) return '${l.unit} ${l.address} ${l.client} ${l.roommates.join(' ')}'.toLowerCase().contains(q);
      return switch (_view) {
        'due' => l.isDue,
        'later' => l.daysLeft != null && !l.isDue,
        'open' => l.daysLeft == null,
        _ => true,
      };
    }).toList()
      ..sort((a, b) => (a.daysLeft ?? 1 << 30).compareTo(b.daysLeft ?? 1 << 30));
    final days = switch (_kind) {
      'suite' => '${data.dueSuite} days',
      'residential' => '${data.dueResidential} days',
      _ => '${data.dueResidential}/${data.dueSuite} days',
    };
    final dueNow = due(_kind);

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: TabSearchField(controller: _search, hint: 'Search unit, client, address…', onChanged: () => setState(() {})),
      ),
      ChipRow(
        selected: _kind,
        onSelect: (k) => setState(() => _kind = k),
        options: [
          ChipOption('all', 'All', count: due('all'), alert: true),
          ChipOption('suite', 'Suites', count: due('suite'), alert: true),
          ChipOption('residential', 'Residential', count: due('residential'), alert: true),
        ],
      ),
      const SizedBox(height: 4),
      FilterTiles(
        selected: q.isEmpty ? _view : '',
        onSelect: (v) => setState(() {
          _view = v;
          _search.clear();
        }),
        tiles: [
          FilterTile('due', 'Ending or past', '$dueNow', note: days, alert: dueNow > 0),
          FilterTile('later', 'Later', '${inKind.where((l) => l.daysLeft != null && !l.isDue).length}'),
          FilterTile('open', 'No end date', '${inKind.where((l) => l.daysLeft == null).length}'),
          FilterTile('all', 'All', '${inKind.length}'),
        ],
      ),
      if (data.residentialError.isNotEmpty)
        Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 0), child: Text(data.residentialError, style: TextStyle(fontSize: 12, color: kAlertColor))),
      const SizedBox(height: 6),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.event_available_rounded, title: 'No leases here')])
              : ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 28),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _LeaseCard(
                    lease: shown[i],
                    onUpdate: () {
                      _opened = shown[i].account;
                      openUrl(context, Uri.parse(shown[i].updateUrl));
                    },
                  ),
                ),
        ),
      ),
    ]);
  }
}

class _LeaseCard extends StatelessWidget {
  final Lease lease;
  final VoidCallback onUpdate;
  const _LeaseCard({required this.lease, required this.onUpdate});

  @override
  Widget build(BuildContext context) {
    final l = lease;
    final days = l.daysLeft;
    final muted = TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant);
    final place = [l.unit, l.address].where((p) => p.isNotEmpty).toSet().join(' · ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(l.client, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
            if (days != null)
              Pill(
                days < 0 ? 'ended ${-days}d ago' : (days == 0 ? 'ends today' : '$days days'),
                days < 0 ? kAlertColor : (l.isDue ? Colors.orange.shade800 : Colors.grey.shade600),
              ),
          ]),
          if (l.roommates.isNotEmpty) Text('with ${l.roommates.join(', ')}', style: muted),
          Text(place, style: muted),
          Row(children: [
            Expanded(
              child: Text(
                [if (l.end.isNotEmpty) 'Ends ${shortDay(l.end)}' else 'No end date', if (l.rent != null && l.rent! > 0) '${usd(l.rent!)}/mo'].join(' · '),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            if (l.updateUrl.isNotEmpty)
              TextButton(style: TextButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: onUpdate, child: const Text('Update lease ↗')),
          ]),
        ]),
      ),
    );
  }
}
