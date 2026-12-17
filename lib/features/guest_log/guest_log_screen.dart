import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/api/ajops_api.dart';
import '../../core/api/api_client.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/site_chip.dart';
import '../../core/widgets/tab_widgets.dart';

const _path = '/ops/reception/visits';
const _types = {'appointment': 'Appointment', 'walk_in': 'Walk-in', 'returning_visitor': 'Returning', 'tour': 'Tour'};

String _s(dynamic v) => v == null ? '' : '$v'.trim();

class Visit {
  final int id;
  final String code, name, phone, email, host, hostType, type, status, note;

  /// Clock times at the site, as recorded.
  final DateTime? inAt, outAt, notifiedAt;

  Visit.fromJson(Map j)
      : id = int.tryParse(_s(j['id'])) ?? 0,
        code = _s(j['code']),
        name = _s((j['guest'] as Map?)?['full_name']),
        phone = _s((j['guest'] as Map?)?['phone']),
        email = _s((j['guest'] as Map?)?['email']),
        host = _s(j['host_label']),
        hostType = _s(j['host_type']),
        type = _types[_s(j['visit_type'])] ?? _s(j['visit_type']),
        status = _s(j['status']),
        note = _s(j['notes']),
        inAt = DateTime.tryParse(_s(j['check_in_at'])),
        outAt = DateTime.tryParse(_s(j['check_out_at'])),
        notifiedAt = DateTime.tryParse(_s(j['notified_at']));

  bool get isHere => status != 'checked_out';
  bool get canNotify => status == 'checked_in' && hostType != 'tour';
}

final visitsProvider = FutureProvider<List<Visit>>((ref) async {
  final resp = await ApiClient.instance.dio.get(_path, queryParameters: {'limit': 500});
  return [for (final v in (resp.data as Map)['visits'] as List? ?? const []) Visit.fromJson(v as Map)];
});

String _clock(DateTime d) => '${d.hour % 12 == 0 ? 12 : d.hour % 12}:${'${d.minute}'.padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';
DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

/// Front desk visits, like AJOps' Guest Log. Editing and deleting a visit stay there.
class GuestLogScreen extends ConsumerStatefulWidget {
  const GuestLogScreen({super.key});

  @override
  ConsumerState<GuestLogScreen> createState() => _GuestLogScreenState();
}

class _GuestLogScreenState extends ConsumerState<GuestLogScreen> {
  final _search = TextEditingController();
  String _view = 'today';
  int? _busy;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.invalidate(visitsProvider));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(visitsProvider);
    try {
      await ref.read(visitsProvider.future);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  Future<void> _run(Visit v, Future<void> Function() action, String done) async {
    setState(() => _busy = v.id);
    try {
      await action();
      if (mounted) toast(context, done);
      await _refresh();
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _notify(Visit v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Text ${v.host}?'),
        content: Text('That ${v.name} is here.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Send')),
        ],
      ),
    );
    if (ok == true && mounted) await _run(v, () => AjopsApi.instance.post('/api/reception/visits/${v.id}/notify', const {}), '${v.host} notified.');
  }

  Future<void> _checkOut(Visit v) => _run(v, () => ApiClient.instance.dio.post('$_path/${v.id}/check-out', data: const {}), '${v.name} checked out.');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Guest Log')),
      body: AsyncBody(value: ref.watch(visitsProvider), onRetry: () => ref.invalidate(visitsProvider), builder: _list),
    );
  }

  Widget _list(List<Visit> visits) {
    final today = _dayOf(DateTime.now());
    final week = DateTime(today.year, today.month, today.day - 6);
    bool inView(Visit v, String view) {
      final day = v.inAt == null ? null : _dayOf(v.inAt!);
      return switch (view) {
        'here' => v.isHere,
        'today' => day == today,
        'week' => day != null && !day.isBefore(week),
        _ => true,
      };
    }

    int count(String view) => visits.where((v) => inView(v, view)).length;
    final q = _search.text.trim().toLowerCase();
    final shown = visits.where((v) => q.isEmpty ? inView(v, _view) : '${v.code} ${v.name} ${v.host} ${v.phone}'.toLowerCase().contains(q)).toList();

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: TabSearchField(controller: _search, hint: 'Search visitor or client…', onChanged: () => setState(() {})),
      ),
      FilterTiles(
        selected: q.isEmpty ? _view : '',
        onSelect: (v) => setState(() {
          _view = v;
          _search.clear();
        }),
        tiles: [
          FilterTile('today', 'Today', '${count('today')}'),
          FilterTile('here', 'Not checked out', '${count('here')}'),
          FilterTile('week', 'Last 7 days', '${count('week')}'),
          FilterTile('all', 'All', '${visits.length}'),
        ],
      ),
      const SizedBox(height: 6),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.badge_outlined, title: 'No visitors here')])
              : ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 28),
                  itemCount: shown.length,
                  itemBuilder: (_, i) {
                    final day = shown[i].inAt == null ? null : _dayOf(shown[i].inAt!);
                    final before = i == 0 || shown[i - 1].inAt == null ? null : _dayOf(shown[i - 1].inAt!);
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (day != null && day != before)
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 4),
                          child: Text(day == today ? 'Today' : '${day.month}/${day.day}/${day.year}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                        ),
                      _card(shown[i]),
                      const SizedBox(height: 8),
                    ]);
                  },
                ),
        ),
      ),
    ]);
  }

  Widget _card(Visit v) {
    final busy = _busy == v.id;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => showDetailSheet<void>(context, (_, scroll) => _VisitSheet(visit: v, scroll: scroll), size: 0.6),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(v.name, style: const TextStyle(fontWeight: FontWeight.w700))),
              if (v.outAt != null)
                Pill('Out ${_clock(v.outAt!)}', Colors.grey.shade600)
              else if (v.notifiedAt != null)
                Pill('Notified ${_clock(v.notifiedAt!)}', Colors.blue.shade700)
              else
                Pill('Here', Colors.green.shade700),
            ]),
            Text(
              [if (v.inAt != null) 'In ${_clock(v.inAt!)}', if (v.host.isNotEmpty && v.host != v.type) 'for ${v.host}', v.type].where((t) => t.isNotEmpty).join(' · '),
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            if (v.isHere)
              Row(children: [
                if (v.canNotify)
                  TextButton(style: TextButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: busy ? null : () => _notify(v), child: const Text('Notify client')),
                const Spacer(),
                TextButton(style: TextButton.styleFrom(visualDensity: VisualDensity.compact), onPressed: busy ? null : () => _checkOut(v), child: Text(busy ? 'Working…' : 'Check out')),
              ]),
          ]),
        ),
      ),
    );
  }
}

class _VisitSheet extends StatefulWidget {
  final Visit visit;
  final ScrollController scroll;
  const _VisitSheet({required this.visit, required this.scroll});

  @override
  State<_VisitSheet> createState() => _VisitSheetState();
}

class _VisitSheetState extends State<_VisitSheet> {
  final _note = TextEditingController();
  List<Map>? _notes;
  String? _error;
  bool _saving = false;

  String get _url => '$_path/${widget.visit.id}/notes';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load({String? add}) async {
    try {
      final resp = add == null ? await ApiClient.instance.dio.get(_url) : await ApiClient.instance.dio.post(_url, data: {'note': add});
      if (!mounted) return;
      setState(() {
        _notes = ((resp.data as Map)['notes'] as List? ?? const []).cast<Map>();
        _error = null;
        if (add != null) _note.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  Future<void> _add() async {
    final text = _note.text.trim();
    if (text.isEmpty || _saving) return;
    setState(() => _saving = true);
    await _load(add: text);
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _text() async {
    final v = widget.visit;
    // Same line and note as "Text" in AJOps' Guest Log.
    await showTextSheet(context, name: v.name, phone: v.phone, from: '980-859-2572', send: (message) => AjopsApi.instance.post('/api/reception/visits/${v.id}/text', {'message': message}));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.visit;
    return ListView(controller: widget.scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), children: [
      Text(v.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
      ContactButtons(name: v.name, phone: v.phone, email: v.email, onText: _text),
      const SizedBox(height: 6),
      DetailRow('Guest ID', v.code),
      DetailRow('Client', v.host),
      DetailRow('Phone', dashPhone(v.phone)),
      DetailRow('Email', v.email),
      DetailRow('At check-in', v.note),
      const SectionTitle('Notes'),
      if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
      for (final n in _notes ?? const <Map>[])
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_s(n['note'])),
            Text('${_s(n['author'])} · ${_s(n['created_at'])}', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
      const SizedBox(height: 6),
      TextField(
        controller: _note,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: 'Add a note', isDense: true, suffixIcon: IconButton(onPressed: _saving ? null : _add, icon: const Icon(Icons.send_rounded))),
        onSubmitted: (_) => _add(),
      ),
    ]);
  }
}
