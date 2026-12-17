import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/api/api_client.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/customer_picker.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/site_chip.dart';
import '../../core/widgets/tab_widgets.dart';

String _s(dynamic v) => v == null ? '' : '$v'.trim();

class Reservation {
  final String ref, room, date, time, status, statusLabel, name, email, phone, notes, adminNotes;
  final double amount;

  /// Clock time at the site.
  final DateTime? start, end;

  Reservation.fromJson(Map j)
      : ref = _s(j['friendly_ref']),
        room = _s(j['resource_name']),
        date = _s(j['date_display']),
        time = _s(j['time_display']),
        status = _s(j['status']),
        statusLabel = _s(j['status_label']),
        name = _s(j['customer_name']),
        email = _s(j['customer_email']),
        phone = _s(j['customer_phone']),
        notes = _s(j['customer_notes']),
        adminNotes = _s(j['admin_notes']),
        amount = double.tryParse(_s(j['amount'])) ?? 0,
        start = DateTime.tryParse(_s(j['start_at_local'])),
        end = DateTime.tryParse(_s(j['end_at_local']));

  bool get isOff => const {'cancelled', 'admin_archived', 'void_internal', 'refunded', 'failed', 'in_cart'}.contains(status);
  bool get isComing => !isOff && end != null && end!.isAfter(DateTime.now());

  Color get color => switch (status) {
        'confirmed' || 'paid' => Colors.green.shade700,
        _ when isOff => Colors.grey.shade600,
        _ => Colors.orange.shade800,
      };
}

final reservationsProvider = FutureProvider<List<Reservation>>((ref) async {
  final resp = await ApiClient.instance.dio.get('/ops/reservations', queryParameters: {'per_page': 200});
  return [for (final r in (resp.data as Map)['reservations'] as List? ?? const []) Reservation.fromJson(r as Map)];
});

/// Room reservations: who comes when, and a new booking without payment, as in AJOps.
class ReservationsScreen extends ConsumerStatefulWidget {
  const ReservationsScreen({super.key});

  @override
  ConsumerState<ReservationsScreen> createState() => _ReservationsScreenState();
}

class _ReservationsScreenState extends ConsumerState<ReservationsScreen> {
  final _search = TextEditingController();
  String _view = 'coming';

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.invalidate(reservationsProvider));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(reservationsProvider);
    try {
      await ref.read(reservationsProvider.future);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  Future<void> _book() async {
    final booked = await showModalBottomSheet<bool>(context: context, isScrollControlled: true, useSafeArea: true, showDragHandle: true, builder: (_) => const _BookSheet());
    if (booked == true && mounted) {
      toast(context, 'Booked.');
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('Reservations')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _book, icon: const Icon(Icons.add_rounded), label: const Text('Book')),
      body: AsyncBody(value: ref.watch(reservationsProvider), onRetry: () => ref.invalidate(reservationsProvider), builder: _list),
    );
  }

  Widget _list(List<Reservation> rows) {
    final now = DateTime.now();
    bool inView(Reservation r, String view) => switch (view) {
          'coming' => r.isComing,
          'today' => !r.isOff && r.start != null && r.start!.year == now.year && r.start!.month == now.month && r.start!.day == now.day,
          'past' => !r.isOff && !r.isComing,
          _ => r.isOff,
        };
    int count(String view) => rows.where((r) => inView(r, view)).length;
    final q = _search.text.trim().toLowerCase();
    final shown = rows.where((r) => q.isEmpty ? inView(r, _view) : '${r.ref} ${r.name} ${r.email} ${r.phone} ${r.room}'.toLowerCase().contains(q)).toList();
    // Next one first; what is over, latest first.
    final ahead = q.isEmpty && (_view == 'coming' || _view == 'today');
    final none = DateTime(2000);
    shown.sort((a, b) => ahead ? (a.start ?? none).compareTo(b.start ?? none) : (b.start ?? none).compareTo(a.start ?? none));

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: TabSearchField(controller: _search, hint: 'Search name, phone, room…', onChanged: () => setState(() {})),
      ),
      FilterTiles(
        selected: q.isEmpty ? _view : '',
        onSelect: (v) => setState(() {
          _view = v;
          _search.clear();
        }),
        tiles: [
          FilterTile('today', 'Today', '${count('today')}'),
          FilterTile('coming', 'Upcoming', '${count('coming')}'),
          FilterTile('past', 'Past', '${count('past')}'),
          FilterTile('off', 'Cancelled', '${count('off')}'),
        ],
      ),
      const SizedBox(height: 6),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.event_outlined, title: 'No reservations here')])
              : ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 90),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _card(shown[i]),
                ),
        ),
      ),
    ]);
  }

  Widget _card(Reservation r) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${r.date} · ${r.time}', style: const TextStyle(fontWeight: FontWeight.w700))),
            Pill(r.statusLabel.isEmpty ? r.status : r.statusLabel, r.color),
          ]),
          Text(r.name.isEmpty ? r.email : r.name, style: const TextStyle(fontSize: 15)),
          Text(
            [r.room, if (r.amount > 0) '\$${r.amount.toStringAsFixed(2)}', r.ref].where((t) => t.isNotEmpty).join(' · '),
            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          for (final note in [r.notes, r.adminNotes])
            if (note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 12)),
          ContactButtons(name: r.name, phone: r.phone, email: r.email),
        ]),
      ),
    );
  }
}

class _BookSheet extends StatefulWidget {
  const _BookSheet();

  @override
  State<_BookSheet> createState() => _BookSheetState();
}

class _BookSheetState extends State<_BookSheet> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _notes = TextEditingController();
  String _customerId = '';
  String _date = DateField.iso(DateTime.now());
  TimeOfDay? _start;
  TimeOfDay? _end;

  /// "9:00 AM – 10:00 AM · Booked" for the chosen day; null while loading.
  List<String>? _taken;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadTaken();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _loadTaken() async {
    final date = _date, day = DateTime.parse(date);
    setState(() => _taken = null);
    var taken = <String>[];
    try {
      // A day wider on each side: the server reads these in its own time zone.
      final resp = await ApiClient.instance.dio.get('/ops/reservations/busy', queryParameters: {
        'start': DateField.iso(DateTime(day.year, day.month, day.day - 1)),
        'end': DateField.iso(DateTime(day.year, day.month, day.day + 2)),
      });
      final next = DateTime(day.year, day.month, day.day + 1);
      final events = [
        for (final e in ((resp.data as Map)['events'] as List? ?? const []).cast<Map>())
          (start: DateTime.tryParse(_s(e['start'])), end: DateTime.tryParse(_s(e['end'])), title: _s(e['title'])),
      ].where((e) => e.start != null && e.end != null && e.start!.isBefore(next) && e.end!.isAfter(day)).toList()
        ..sort((a, b) => a.start!.compareTo(b.start!));
      if (!mounted) return;
      taken = [for (final e in events) '${TimeOfDay.fromDateTime(e.start!).format(context)} – ${TimeOfDay.fromDateTime(e.end!).format(context)} · ${e.title}'];
    } catch (_) {
      taken = ['Could not load the calendar. The time is checked again when you book.'];
    }
    if (mounted && date == _date) setState(() => _taken = taken);
  }

  Future<void> _pickTime(bool start) async {
    final picked = await showTimePicker(context: context, initialTime: (start ? _start : _end) ?? (start ? const TimeOfDay(hour: 9, minute: 0) : _later(_start)));
    if (picked == null) return;
    setState(() {
      if (start) {
        _start = picked;
        _end ??= _later(picked);
      } else {
        _end = picked;
      }
    });
  }

  /// One hour later, staying on the same day.
  static TimeOfDay _later(TimeOfDay? t) => t == null ? const TimeOfDay(hour: 10, minute: 0) : (t.hour >= 23 ? const TimeOfDay(hour: 23, minute: 59) : TimeOfDay(hour: t.hour + 1, minute: t.minute));

  Future<void> _pickCustomer() async {
    final picked = await pickCustomer(context);
    final c = picked?.customer;
    if (c == null) return;
    setState(() {
      _customerId = c.stripeCustomerId;
      _name.text = c.displayName;
      _email.text = c.email;
    });
  }

  Future<void> _save() async {
    String hm(TimeOfDay t) => '${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}';
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ApiClient.instance.dio.post('/ops/reservations/create', data: {
        'date': _date,
        'start_time': hm(_start!),
        'end_time': hm(_end!),
        'customer_name': _name.text.trim(),
        if (_email.text.trim().isNotEmpty) 'customer_email': _email.text.trim(),
        if (_customerId.isNotEmpty) 'stripe_customer_id': _customerId,
        if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      });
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
    final start = _start, end = _end;
    final ordered = start != null && end != null && (end.hour * 60 + end.minute) > (start.hour * 60 + start.minute);
    final today = DateTime.now();
    Widget time(String label, TimeOfDay? value, bool isStart) => Expanded(
          child: InkWell(
            onTap: () => _pickTime(isStart),
            child: InputDecorator(isEmpty: value == null, decoration: InputDecoration(labelText: label, isDense: true), child: Text(value?.format(context) ?? '')),
          ),
        );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(context).viewInsets.bottom + 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        const Text('Book the room', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text('No payment is taken.', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        DateField(
          label: 'Date',
          value: _date,
          first: DateTime(today.year, today.month, today.day),
          onChanged: (d) {
            _date = d;
            _loadTaken();
          },
        ),
        const SizedBox(height: 6),
        if (_taken == null)
          const LinearProgressIndicator()
        else if (_taken!.isEmpty)
          Text('Free all day', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.green.shade700))
        else
          for (final t in _taken!) Text(t, style: TextStyle(fontSize: 12, color: kAlertColor)),
        const SizedBox(height: 10),
        Row(children: [time('From', start, true), const SizedBox(width: 10), time('To', end, false)]),
        if (start != null && end != null && !ordered) Padding(padding: const EdgeInsets.only(top: 4), child: Text('End must be after the start.', style: TextStyle(fontSize: 12, color: kAlertColor))),
        const SizedBox(height: 10),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: 'Name',
            isDense: true,
            suffixIcon: IconButton(tooltip: 'Pick a customer', onPressed: _pickCustomer, icon: const Icon(Icons.person_search_rounded)),
          ),
          // A typed name is no longer the picked customer.
          onChanged: (_) => setState(() => _customerId = ''),
        ),
        const SizedBox(height: 10),
        TextField(controller: _email, keyboardType: TextInputType.emailAddress, autocorrect: false, decoration: const InputDecoration(labelText: 'Email', isDense: true)),
        const SizedBox(height: 10),
        TextField(controller: _notes, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Internal note', isDense: true)),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 14),
        FilledButton(onPressed: ordered && _name.text.trim().isNotEmpty && !_saving ? _save : null, child: Text(_saving ? 'Booking…' : 'Book')),
      ]),
    );
  }
}
