import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/site_chip.dart';
import '../../core/widgets/tab_widgets.dart';
import 'rentec_property_api.dart';

final tenantsProvider = FutureProvider<List<Tenant>>((ref) async => (await RentecPropertyApi.instance.tenants()).where((t) => t.active).toList());
final caseListProvider = FutureProvider<CaseList>((ref) => RentecPropertyApi.instance.caseList());

/// Who is behind and where their case stands, by household, with the same numbers as AJOps' Rentec → Tenants.
/// A court result is recorded here too; new cases and late notices stay in AJOps.
class TenantsScreen extends ConsumerStatefulWidget {
  const TenantsScreen({super.key});

  @override
  ConsumerState<TenantsScreen> createState() => _TenantsScreenState();
}

class _TenantsScreenState extends ConsumerState<TenantsScreen> {
  final _search = TextEditingController();
  String _group = 'Residential';
  String _view = 'behind';

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      ref.invalidate(tenantsProvider);
      ref.invalidate(caseListProvider);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await RentecPropertyApi.instance.sync(const ['tenants']);
    } catch (e) {
      if (mounted) toast(context, 'Rentec sync: ${friendlyError(e)}');
    }
    if (!mounted) return;
    ref.invalidate(caseListProvider);
    try {
      ref.invalidate(tenantsProvider);
      await ref.read(tenantsProvider.future);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cases = ref.watch(caseListProvider).valueOrNull;
    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Tenants')),
      body: AsyncBody(value: ref.watch(tenantsProvider), onRetry: () => ref.invalidate(tenantsProvider), builder: (rows) => _list(rows, cases)),
    );
  }

  Widget _list(List<Tenant> rows, CaseList? cases) {
    final homes = Household.group(rows, cases?.cases ?? const {});
    final groups = homes.map((h) => h.first.group).where((g) => g.isNotEmpty).toSet().toList()..sort();
    // Sites without residential tenants open on everyone.
    final group = groups.contains(_group) ? _group : '';
    int behind(String g) => homes.where((h) => (g.isEmpty || h.first.group == g) && h.isBehind).length;
    final inGroup = homes.where((h) => group.isEmpty || h.first.group == group).toList();
    int count(String view) => inGroup.where((h) => h.inView(view)).length;
    final total = inGroup.where((h) => h.isBehind).fold<double>(0, (sum, h) => sum + h.owed);
    final q = _search.text.trim().toLowerCase();
    final digits = q.replaceAll(RegExp(r'\D'), '');
    // A search looks through every tenant, behind or not.
    final shown = (q.isEmpty
        ? inGroup.where((h) => h.inView(_view))
        : homes.where((h) => h.members.any((t) =>
            '${t.name} ${t.place} ${t.premises} ${t.email}'.toLowerCase().contains(q) || (digits.length >= 4 && t.phone.replaceAll(RegExp(r'\D'), '').contains(digits)))))
        .toList()
      ..sort((a, b) => b.owed.compareTo(a.owed));
    final due = count('due');

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: TabSearchField(controller: _search, hint: 'Search name, property, phone…', onChanged: () => setState(() {})),
      ),
      if (groups.length > 1)
        ChipRow(
          selected: group,
          onSelect: (g) => setState(() => _group = g),
          options: [
            for (final g in groups) ChipOption(g, g, count: behind(g), alert: true),
            ChipOption('', 'All', count: behind(''), alert: true),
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
          FilterTile('behind', 'Behind', '${count('behind')}', note: usd(total, cents: false), alert: count('behind') > 0),
          if (cases != null) ...[
            if (due > 0) FilterTile('due', 'To do now', '$due', alert: true),
            FilterTile('none', 'No case yet', '${count('none')}'),
            FilterTile('court', 'Court', '${count('court')}'),
            FilterTile('judgment', 'File writ', '${count('judgment')}'),
            FilterTile('writ', 'Writ filed', '${count('writ')}'),
            FilterTile('lockout', 'Padlocking', '${count('lockout')}'),
            FilterTile('hold', 'Giving time', '${count('hold')}'),
          ],
          FilterTile('everyone', 'All tenants', '${inGroup.length}'),
        ],
      ),
      const SizedBox(height: 6),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.people_outline_rounded, title: 'No tenants here')])
              : ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 28),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _HouseholdCard(home: shown[i], onTap: () => _open(shown[i])),
                ),
        ),
      ),
    ]);
  }

  void _open(Household opened) {
    showDetailSheet<void>(context, (_, scroll) => Consumer(builder: (context, ref, _) {
          final cases = ref.watch(caseListProvider).valueOrNull;
          // Same people, with the case as it is now: a result saved below shows at once.
          final home = Household(opened.members, [for (final t in opened.members) ?cases?.cases[t.key]]);
          final shown = home.shownCase;
          return ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(home.place.isEmpty ? home.first.name : home.place, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
              if (home.owed > 0) _Owed(home.owed),
            ]),
            if (home.premises.isNotEmpty) ContactButtons(name: '', address: home.premises),
            const SizedBox(height: 6),
            if (shown != null) ...[
              DetailRow('Case', shown.text),
              DetailRow('To do now', home.due, color: kAlertColor),
              DetailRow('Judgment', shown.judged.isEmpty ? '' : longDay(shown.judged)),
              DetailRow('Last note', shown.note),
            ],
            DetailRow('Late notice', home.lastNotice.isEmpty ? '' : longDay(home.lastNotice.split(' ').first)),
            if (shown != null && cases != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: cases.canEdit
                    ? FilledButton.icon(
                        onPressed: () => _result(context, home, shown),
                        icon: const Icon(Icons.gavel_rounded, size: 18),
                        label: const Text('Record result'),
                      )
                    : Text(cases.problem.isEmpty ? 'View only.' : 'Result cannot be saved now: ${cases.problem}', style: TextStyle(fontSize: 12, color: kAlertColor)),
              ),
            for (final t in home.members) ...[
              const Divider(height: 24),
              Row(children: [
                Expanded(child: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w700))),
                if (t.rentecUrl.isNotEmpty)
                  TextButton(
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: () => openUrl(context, Uri.parse(t.rentecUrl)),
                    child: const Text('Rentec ↗'),
                  ),
              ]),
              if (t.phone.isNotEmpty || t.email.isNotEmpty)
                Text([dashPhone(t.phone), t.email].where((v) => v.isNotEmpty).join(' · '), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ContactButtons(name: t.name, phone: t.phone, email: t.email),
            ],
          ]);
        }));
  }

  Future<void> _result(BuildContext sheet, Household home, TenantCase current) async {
    final saved = await showModalBottomSheet<bool>(
      context: sheet,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _ResultForm(home: home, current: current),
    );
    if (saved == true && mounted) {
      ref.invalidate(caseListProvider);
      toast(context, 'Saved.');
    }
  }
}

class _Owed extends StatelessWidget {
  final double amount;
  const _Owed(this.amount);

  @override
  Widget build(BuildContext context) => Text(
        usd(amount),
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Theme.of(context).brightness == Brightness.dark ? Colors.red.shade300 : kAlertColor),
      );
}

class _HouseholdCard extends StatelessWidget {
  final Household home;
  final VoidCallback onTap;
  const _HouseholdCard({required this.home, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final shown = home.shownCase;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final t in home.members) Text(t.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(home.place, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                if (shown != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(spacing: 6, runSpacing: 4, children: [
                      if (home.due.isNotEmpty) Pill(home.due, kAlertColor),
                      Pill(shown.text, shown.isOpen ? Colors.blue.shade700 : Colors.grey.shade600),
                    ]),
                  ),
              ]),
            ),
            if (home.owed > 0) _Owed(home.owed),
          ]),
        ),
      ),
    );
  }
}

/// Same choices and dates as "Update status" in AJOps (CaseStatus.tsx). Everyone in the case moves together.
class _ResultForm extends StatefulWidget {
  final Household home;
  final TenantCase current;
  const _ResultForm({required this.home, required this.current});

  @override
  State<_ResultForm> createState() => _ResultFormState();
}

class _ResultFormState extends State<_ResultForm> {
  static const _choices = [
    ('continued', 'Continued'),
    ('judgment', 'Judgment'),
    ('hold', 'Giving time'),
    ('writ', 'Writ filed'),
    ('lockout', 'Padlocking'),
    ('dismissed', 'Dismissed'),
    ('closed', 'Closed'),
    ('court', 'Court date / refiled'),
  ];
  final _note = TextEditingController();
  final _room = TextEditingController();
  String _time = '';
  final _today = todayIso();
  late String _judged;
  String _status = '';
  String _date = '';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final court = widget.current.courtDay;
    _judged = court.isNotEmpty && court.compareTo(_today) <= 0 ? court : _today;
  }

  @override
  void dispose() {
    _note.dispose();
    _room.dispose();
    super.dispose();
  }

  /// Weekdays the NC courts are closed. Same list as AJOps (evictionStatus.ts): add each new year in both.
  static const _courtHolidays = {
    '2026-11-11', '2026-11-26', '2026-11-27', '2026-12-24', '2026-12-25', '2026-12-28', //
    '2027-01-01', '2027-01-18', '2027-03-26', '2027-05-31', '2027-07-05', '2027-09-06', '2027-11-11', '2027-11-25',
    '2027-11-26', '2027-12-23', '2027-12-24', '2027-12-27', //
    '2028-01-03', '2028-01-17', '2028-04-14', '2028-05-29', '2028-07-04', '2028-09-04', '2028-11-10', '2028-11-23',
    '2028-11-24', '2028-12-22', '2028-12-25', '2028-12-26',
  };

  /// First day to ask for the writ: 10 days to appeal, then the next day the court is open.
  static String _writFrom(String judged) {
    final from = DateTime.parse(judged);
    var day = DateTime(from.year, from.month, from.day + 10);
    while (day.weekday > DateTime.friday || _courtHolidays.contains(DateField.iso(day))) {
      day = DateTime(day.year, day.month, day.day + 1);
    }
    return DateField.iso(day);
  }

  void _choose(String status) => setState(() {
        final now = DateTime.now();
        final waiting = status == widget.current.kind && (status == 'court' || status == 'lockout') && widget.current.date != 'new-filing';
        _status = status;
        _date = switch (status) {
          'judgment' => _writFrom(_judged),
          'writ' => _today,
          'hold' => DateField.iso(DateTime(now.year, now.month, now.day + 10)),
          'court' || 'lockout' when waiting => widget.current.date,
          _ => '',
        };
        // To add or correct the time and room of the date it already has.
        _time = waiting ? widget.current.time : '';
        _room.text = waiting ? widget.current.room : '';
      });

  bool get _unchanged => _status == 'continued' && _date == widget.current.courtDay;
  bool get _toCourt => _status == 'continued' || _status == 'court';
  bool get _timed => _toCourt || _status == 'lockout';
  bool get _needsDate => const {'continued', 'judgment', 'hold', 'writ', 'lockout'}.contains(_status);
  bool get _ready => _status.isNotEmpty && !_unchanged && (!_needsDate || _date.isNotEmpty) && !_saving;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await RentecPropertyApi.instance.saveCase(
        widget.home.members,
        status: _status,
        date: _status == 'court' && _date.isEmpty ? 'new-filing' : _date,
        judged: _status == 'judgment' ? _judged : '',
        note: _note.text.trim(),
        time: _timed && _date.isNotEmpty ? _time : '',
        room: _toCourt && _date.isNotEmpty ? _room.text.trim() : '',
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = switch (_status) {
      'continued' => 'New court date',
      'judgment' => 'File writ from',
      'hold' => 'Decide by',
      'writ' => 'Filed on',
      'lockout' => 'Padlocking date',
      'court' => 'Court date, blank if none yet',
      _ => '',
    };
    final now = DateTime.now();
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(context).viewInsets.bottom + 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(widget.home.members.map((t) => t.name).join(', '), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        Text('Now: ${widget.current.text}', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, children: [
          for (final (key, name) in _choices) ChoiceChip(label: Text(name), showCheckmark: false, selected: _status == key, onSelected: (_) => _choose(key)),
        ]),
        if (_status == 'judgment') ...[
          const SizedBox(height: 10),
          DateField(
            label: 'Judgment date',
            value: _judged,
            last: now,
            onChanged: (d) => setState(() {
              _judged = d;
              _date = _writFrom(d);
            }),
          ),
        ],
        if (label.isNotEmpty) ...[
          const SizedBox(height: 10),
          DateField(
            label: label,
            value: _date,
            clearable: _status == 'court',
            first: _status == 'judgment' ? DateTime.parse(_judged) : (_status == 'hold' ? DateTime(now.year, now.month, now.day) : null),
            onChanged: (d) => setState(() => _date = d),
          ),
          if (_status == 'judgment')
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(_date.compareTo('2029') < 0 ? '10 days, past weekends and court holidays.' : '10 days, past a weekend. Check court holidays.', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant))),
          if (_unchanged) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Same as the current date. For time or room only, pick Court date / refiled.', style: TextStyle(fontSize: 12, color: kAlertColor))),
        ],
        if (_timed && _date.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: InkWell(
                onTap: () async {
                  final parts = _time.split(':');
                  final picked = await showTimePicker(
                    context: context,
                    initialTime: parts.length == 2 ? TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])) : const TimeOfDay(hour: 9, minute: 0),
                  );
                  if (picked != null && mounted) setState(() => _time = '${'${picked.hour}'.padLeft(2, '0')}:${'${picked.minute}'.padLeft(2, '0')}');
                },
                child: InputDecorator(
                  isEmpty: _time.isEmpty,
                  decoration: InputDecoration(
                    labelText: 'Time',
                    isDense: true,
                    suffixIcon: _time.isEmpty ? const Icon(Icons.schedule_rounded, size: 18) : IconButton(icon: const Icon(Icons.clear_rounded), onPressed: () => setState(() => _time = '')),
                  ),
                  child: Text(_time.isEmpty ? '' : TenantCase.clockText(_time)),
                ),
              ),
            ),
            if (_toCourt) ...[
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: _room, maxLength: 40, decoration: const InputDecoration(labelText: 'Courtroom', isDense: true, counterText: ''))),
            ],
          ]),
        ],
        const SizedBox(height: 10),
        TextField(controller: _note, minLines: 1, maxLines: 4, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Note', isDense: true)),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 12),
        FilledButton(onPressed: _ready ? _save : null, child: Text(_saving ? 'Saving…' : 'Save')),
      ]),
    );
  }
}
