import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../core/utils/error_utils.dart';
import 'rentec_api.dart';

/// Post Invoice from a work order, like AJOps' Post: a Rentec expense on the work order's property and vendor,
/// defaulting to the "Unpaid Invoices" holding bank. AJCore-RA starts the memo with `WO #number` (that tag is how
/// the work order shows UNPAID / PAID) and adds the pay link at the end.
class PostInvoiceSheet extends StatefulWidget {
  final WorkOrder workOrder;
  const PostInvoiceSheet({super.key, required this.workOrder});

  @override
  State<PostInvoiceSheet> createState() => _PostInvoiceSheetState();
}

class _PostInvoiceSheetState extends State<PostInvoiceSheet> {
  // The invoice categories staff may pick (owner, 2026-12-10), as named in Rentec.
  static const _categoryNames = ['Repairs', 'Cleaning and Maint', 'Supplies'];

  late final TextEditingController _amount;
  late final TextEditingController _memo;
  final _payLink = TextEditingController();
  late DateTime _date;
  List<({String id, String name})> _categories = const [];
  List<({String id, String name, bool holding})> _banks = const [];
  String? _category;
  String? _bank;
  final List<PlatformFile> _files = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  WorkOrder get w => widget.workOrder;

  @override
  void initState() {
    super.initState();
    _amount = TextEditingController(text: w.cost > 0 ? w.cost.toStringAsFixed(2) : '');
    _memo = TextEditingController(text: w.issue);
    _date = DateTime.now();
    _loadRefs();
  }

  @override
  void dispose() {
    _amount.dispose();
    _memo.dispose();
    _payLink.dispose();
    super.dispose();
  }

  String _s(dynamic v) => v == null ? '' : v.toString().trim();

  Future<void> _loadRefs() async {
    try {
      final results = await Future.wait([RentecApi.instance.rows(w.account, 'accounts'), RentecApi.instance.rows(w.account, 'banks')]);
      final cats = <({String id, String name})>[];
      for (final name in _categoryNames) {
        final hit = results[0].where((r) => _s(r['name']).toLowerCase() == name.toLowerCase() && r['category_id'] != null && r['archived'] != true);
        if (hit.isNotEmpty) cats.add((id: _s(hit.first['category_id']), name: _s(hit.first['name'])));
      }
      final banks = results[1]
          .where((r) => r['archived'] != true && _s(r['bank_id']).isNotEmpty)
          .map((r) => (id: _s(r['bank_id']), name: _s(r['account_name']).isNotEmpty ? _s(r['account_name']) : 'Bank #${_s(r['bank_id'])}', holding: r['_unpaid_holding'] == true))
          .toList();
      if (!mounted) return;
      setState(() {
        _categories = cats;
        _banks = banks;
        _bank = banks.where((b) => b.holding).map((b) => b.id).firstOrNull;
        _loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = friendlyError(e); });
    }
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'heic']);
    if (!mounted) return;
    setState(() => _files.addAll(files.where((f) => f.path != null)));
  }

  String get _dateText => _date.toIso8601String().substring(0, 10);

  Future<void> _save() async {
    final amount = double.tryParse(_amount.text.trim());
    if (_category == null) return setState(() => _error = 'Choose a category.');
    if (amount == null || amount <= 0) return setState(() => _error = 'Enter the amount.');
    final link = _payLink.text.trim();
    if (link.isNotEmpty && !RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(link)) {
      return setState(() => _error = 'The pay link must start with http:// or https://.');
    }
    setState(() { _saving = true; _error = null; });
    try {
      final transactionId = await RentecApi.instance.postExpense({
        'account': w.account,
        'property_id': '${w.propertyId}',
        if (w.vendorId > 0) 'vendor_id': '${w.vendorId}',
        'category_id': _category,
        if (_bank != null) 'bank_id': _bank,
        'amount': amount.toStringAsFixed(2),
        'transaction_time': _dateText,
        'pmt_type': 'CH',
        'memo': _memo.text.trim(),
        if (link.isNotEmpty) 'pay_link': link,
        'wo_number': w.number,
        'workorder_id': '${w.workorderId}', // AJCore-RA adds the "invoice posted" note to this work order
      });
      // The expense is saved; a failed upload is reported without undoing it.
      for (var i = 0; i < _files.length; i++) {
        await RentecApi.instance.upload(
          account: w.account,
          path: _files[i].path!,
          fileName: invoiceFileName(_files[i].name, property: '${w.propertyId}', ref: transactionId > 0 ? '$transactionId' : 'WO${w.number}', date: _dateText, amount: amount.toStringAsFixed(2), memo: _memo.text.trim(), index: i),
          transactionId: transactionId > 0 ? transactionId : null,
          workorderId: transactionId > 0 ? null : w.workorderId,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() { _saving = false; _error = friendlyError(e); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final noHolding = !_loading && _banks.isNotEmpty && !_banks.any((b) => b.holding);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Post Invoice · WO #${w.number}', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            Text('${w.propertyRenter} · ${w.assignedTo.isEmpty ? 'no vendor' : w.assignedTo}', style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
            const SizedBox(height: 12),
            if (_loading) const LinearProgressIndicator(),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(labelText: 'Category', isDense: true),
              items: [for (final c in _categories) DropdownMenuItem(value: c.id, child: Text(c.name))],
              onChanged: _saving ? null : (v) => setState(() => _category = v),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$', isDense: true),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: _saving
                      ? null
                      : () async {
                          final picked = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 365)));
                          if (picked != null) setState(() => _date = picked);
                        },
                  child: InputDecorator(decoration: const InputDecoration(labelText: 'Date', isDense: true), child: Text(_dateText)),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            TextField(controller: _memo, decoration: const InputDecoration(labelText: 'Memo', isDense: true)),
            const SizedBox(height: 8),
            TextField(controller: _payLink, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Pay link', hintText: 'https://…', isDense: true)),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: _bank,
              decoration: InputDecoration(labelText: 'Bank', isDense: true, helperText: noHolding ? 'No "Unpaid Invoices" bank in this Rentec account.' : null),
              items: [for (final b in _banks) DropdownMenuItem(value: b.id, child: Text(b.name))],
              onChanged: _saving ? null : (v) => setState(() => _bank = v),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              OutlinedButton.icon(onPressed: _saving ? null : _pickFiles, icon: const Icon(Icons.attach_file_rounded, size: 18), label: const Text('Attach invoice')),
              for (final f in _files) InputChip(label: Text(f.name, overflow: TextOverflow.ellipsis), onDeleted: _saving ? null : () => setState(() => _files.remove(f))),
            ]),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 12),
            FilledButton(onPressed: _saving || _loading ? null : _save, child: Text(_saving ? 'Posting…' : 'Post Invoice')),
          ],
        ),
      ),
    );
  }
}
