import 'package:flutter/material.dart';
import '../../core/utils/error_utils.dart';
import 'rentec_api.dart';

/// New Work Order, like AJOps' NEW on Rentec → Work Orders (same AJCore-RA endpoint). Picking a property fills in its
/// current tenant (main tenant first); status is Assigned when a vendor is chosen, else Unassigned.
/// Pops with the new work order number ('' if Rentec's reply carries none), or null when cancelled.
class NewWorkOrderSheet extends StatefulWidget {
  const NewWorkOrderSheet({super.key});

  @override
  State<NewWorkOrderSheet> createState() => _NewWorkOrderSheetState();
}

typedef _Item = ({String id, String label, String search});

class _NewWorkOrderSheetState extends State<NewWorkOrderSheet> {
  // Rentec's priority scale as its Edit Work Order screen labels it.
  static const _priorities = {1: '1 – Lowest', 2: '2 – Low', 3: '3 – Medium', 4: '4 – High', 5: '5 – Highest'};

  final _desc = TextEditingController();
  final _details = TextEditingController();
  final _cost = TextEditingController();
  List<({String id, String label})> _accounts = const [];
  String? _account;
  List<Map<String, dynamic>> _properties = const [];
  Map<String, Map<String, dynamic>> _tenantsById = const {};
  List<_Item> _propertyItems = const [];
  List<_Item> _vendorItems = const [];
  _Item? _property;
  _Item? _vendor;
  String? _renter; // renter_id of the property's current tenant chosen
  int _priority = 1;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  @override
  void dispose() {
    _desc.dispose();
    _details.dispose();
    _cost.dispose();
    super.dispose();
  }

  String _s(dynamic v) => v == null ? '' : v.toString().trim();

  Future<void> _loadAccounts() async {
    try {
      final accounts = await RentecApi.instance.accounts();
      if (!mounted) return;
      setState(() => _accounts = accounts);
      if (accounts.isNotEmpty) await _loadOptions(accounts.first.id);
      if (mounted && accounts.isEmpty) setState(() { _loading = false; _error = 'No Rentec account is set up.'; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = friendlyError(e); });
    }
  }

  Future<void> _loadOptions(String account) async {
    setState(() { _account = account; _loading = true; _error = null; _property = null; _vendor = null; _renter = null; });
    try {
      final o = await RentecApi.instance.workOrderOptions(account);
      if (!mounted) return;
      setState(() {
        _properties = o.properties;
        _tenantsById = {for (final t in o.tenants) _s(t['renter_id']): t};
        _propertyItems = [
          for (final p in o.properties)
            (
              id: _s(p['property_id']),
              label: [p['nickname'], p['address'], p['city']].map(_s).where((v) => v.isNotEmpty).join(' · ') +
                  (_s(p['_parent_nickname']).isNotEmpty ? ' (under ${_s(p['_parent_nickname'])})' : ''),
              search: [p['property_id'], p['nickname'], p['address'], p['city'], p['zip'], p['_parent_nickname']].map(_s).join(' ').toLowerCase(),
            ),
        ];
        _vendorItems = [
          for (final v in o.vendors)
            (
              id: _s(v['vendor_id']),
              label: _s(v['name']).isNotEmpty ? _s(v['name']) : (_s(v['company']).isNotEmpty ? _s(v['company']) : 'Vendor ${_s(v['vendor_id'])}'),
              search: [v['name'], v['company'], v['contact'], v['industry'], v['phone']].map(_s).join(' ').toLowerCase(),
            ),
        ];
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = friendlyError(e); });
    }
  }

  /// Current tenants of the chosen property (no past move-out), main tenant first, that exist in the tenant list.
  List<({String id, String label})> get _currentTenants {
    final p = _properties.where((x) => _s(x['property_id']) == _property?.id).firstOrNull;
    if (p == null) return const [];
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final renters = (p['renters'] as List<dynamic>? ?? const []).whereType<Map>().where((r) {
      final out = _s(r['move_out']);
      return out.isEmpty || (out.length >= 10 ? out.substring(0, 10) : out).compareTo(today) >= 0;
    }).toList()
      ..sort((a, b) => (a['subtenant'] == true ? 1 : 0) - (b['subtenant'] == true ? 1 : 0));
    return [
      for (final r in renters)
        if (_tenantsById.containsKey(_s(r['renter_id'])))
          (id: _s(r['renter_id']), label: _tenantName(_tenantsById[_s(r['renter_id'])]!)),
    ];
  }

  String _tenantName(Map<String, dynamic> t) {
    final name = [t['f_name'], t['l_name']].map(_s).where((v) => v.isNotEmpty).join(' ');
    return name.isNotEmpty ? name : (_s(t['company']).isNotEmpty ? _s(t['company']) : 'Renter ${_s(t['renter_id'])}');
  }

  Future<_Item?> _pick(String title, List<_Item> items) => showModalBottomSheet<_Item>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => _SearchPicker(title: title, items: items),
      );

  Future<void> _save() async {
    if (_account == null) return;
    if (_property == null) return setState(() => _error = 'Choose the property.');
    if (_desc.text.trim().isEmpty) return setState(() => _error = 'Enter a description.');
    final costText = _cost.text.trim();
    final cost = costText.isEmpty ? null : double.tryParse(costText);
    if (costText.isNotEmpty && cost == null) return setState(() => _error = 'Cost must be a number.');
    setState(() { _saving = true; _error = null; });
    try {
      final created = await RentecApi.instance.createWorkOrder({
        'account': _account,
        'property_id': int.parse(_property!.id),
        if (_renter != null) 'renter_id': int.parse(_renter!),
        if (_renter != null) 'contact_renter_id': int.parse(_renter!),
        if (_vendor != null) 'vendor_id': int.parse(_vendor!.id),
        'short_desc': _desc.text.trim(),
        'description': _details.text.trim(),
        'priority': _priority,
        'status': _vendor != null ? 'OpenA' : 'OpenU',
        'cost': ?cost,
      });
      if (!mounted) return;
      if (created.ignored.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            content: Text('Work order #${created.number} was created, but Rentec didn\'t keep the ${created.ignored.join(' and ')}. Set it in Rentec.'),
            actions: [TextButton(onPressed: () => Navigator.of(c).pop(), child: const Text('OK'))],
          ),
        );
      }
      if (mounted) Navigator.of(context).pop(created.number);
    } catch (e) {
      if (mounted) setState(() { _saving = false; _error = friendlyError(e); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tenants = _currentTenants;
    final busy = _saving || _loading;
    Widget pickerField(String label, _Item? value, VoidCallback onTap, {VoidCallback? onClear}) => InkWell(
          onTap: busy ? null : onTap,
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              isDense: true,
              suffixIcon: value != null && onClear != null ? IconButton(icon: const Icon(Icons.clear_rounded, size: 18), onPressed: busy ? null : onClear) : const Icon(Icons.search_rounded, size: 18),
            ),
            child: Text(value?.label ?? 'Choose…', maxLines: 1, overflow: TextOverflow.ellipsis, style: value == null ? TextStyle(color: Colors.grey.shade500) : null),
          ),
        );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('New Work Order', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            if (_loading) const LinearProgressIndicator(),
            if (_accounts.length > 1) ...[
              DropdownButtonFormField<String>(
                initialValue: _account,
                decoration: const InputDecoration(labelText: 'Rentec account', isDense: true),
                items: [for (final a in _accounts) DropdownMenuItem(value: a.id, child: Text(a.label))],
                onChanged: busy ? null : (v) { if (v != null && v != _account) _loadOptions(v); },
              ),
              const SizedBox(height: 8),
            ],
            pickerField('Property *', _property, () async {
              final picked = await _pick('Property', _propertyItems);
              if (picked == null || !mounted) return;
              setState(() {
                _property = picked;
                final current = _currentTenants;
                _renter = current.isNotEmpty ? current.first.id : null; // the property's main current tenant
              });
            }),
            const SizedBox(height: 8),
            if (_property != null)
              DropdownButtonFormField<String?>(
                key: ValueKey('tenant-${_property!.id}'),
                initialValue: _renter,
                decoration: const InputDecoration(labelText: 'Tenant (reported by)', isDense: true),
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('None')),
                  for (final t in tenants) DropdownMenuItem<String?>(value: t.id, child: Text(t.label)),
                ],
                onChanged: busy ? null : (v) => setState(() => _renter = v),
              ),
            if (_property != null) const SizedBox(height: 8),
            TextField(controller: _desc, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Description *', isDense: true)),
            const SizedBox(height: 8),
            TextField(controller: _details, textCapitalization: TextCapitalization.sentences, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'Details', isDense: true)),
            const SizedBox(height: 8),
            pickerField('Vendor', _vendor, () async {
              final picked = await _pick('Vendor', _vendorItems);
              if (picked != null && mounted) setState(() => _vendor = picked);
            }, onClear: () => setState(() => _vendor = null)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  initialValue: _priority,
                  decoration: const InputDecoration(labelText: 'Priority', isDense: true),
                  items: [for (final e in _priorities.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: busy ? null : (v) => setState(() => _priority = v ?? 1),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _cost,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Cost', prefixText: '\$', isDense: true),
                ),
              ),
            ]),
            const SizedBox(height: 4),
            Text(_vendor != null ? 'Status: Assigned' : 'Status: Unassigned (no vendor)', style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 12),
            FilledButton(onPressed: busy ? null : _save, child: Text(_saving ? 'Creating…' : 'Create Work Order')),
          ],
        ),
      ),
    );
  }
}

/// A searchable list: type to filter by label or any searchable text, tap to pick.
class _SearchPicker extends StatefulWidget {
  final String title;
  final List<_Item> items;
  const _SearchPicker({required this.title, required this.items});

  @override
  State<_SearchPicker> createState() => _SearchPickerState();
}

class _SearchPickerState extends State<_SearchPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final shown = q.isEmpty ? widget.items : widget.items.where((i) => i.label.toLowerCase().contains(q) || i.search.contains(q)).toList();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      builder: (context, scroll) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(hintText: 'Search ${widget.title.toLowerCase()}…', prefixIcon: const Icon(Icons.search_rounded), isDense: true),
              onChanged: (v) => setState(() => _q = v),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: scroll,
              itemCount: shown.length,
              itemBuilder: (context, i) => ListTile(dense: true, title: Text(shown[i].label), onTap: () => Navigator.of(context).pop(shown[i])),
            ),
          ),
        ],
      ),
    );
  }
}
