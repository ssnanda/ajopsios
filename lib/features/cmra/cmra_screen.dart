import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/api/api_client.dart';
import '../../core/api/api_interceptors.dart';
import '../../core/api/ops_api.dart';
import '../../core/providers/modules_provider.dart';
import '../../core/utils/error_utils.dart';
import '../../core/widgets/empty_state.dart';
import '../../core/widgets/error_state.dart';
import '../../core/widgets/loading_indicator.dart';
import '../../core/widgets/site_chip.dart';
import '../../core/widgets/tab_widgets.dart';

const _path = '/ops/cmra/mailboxes';

String _s(dynamic v) => v == null ? '' : '$v'.trim();

String _day(String iso) {
  final d = iso.length < 10 ? null : DateTime.tryParse(iso.substring(0, 10));
  return d == null ? '' : '${d.month}/${d.day}/${d.year}';
}

final mailboxesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final resp = await ApiClient.instance.dio.get(_path);
  return [for (final m in (resp.data as Map)['mailboxes'] as List? ?? const []) Map<String, dynamic>.from(m as Map)];
});

/// Document column => Files category. AJCore-RA attaches a file with one of these to the customer's mailbox record.
const _categories = {'id_file_id': 'ID Proof', 'address_proof_file_id': 'Address Proof', 'form_1583_file_id': 'USPS Form 1583'};

/// The details read off the documents. The rest of Form 1583 is filled in on AJOps.
const _idFields = ['applicant_photo_id_type', 'applicant_photo_id_number', 'applicant_photo_id_issuing_entity', 'applicant_photo_id_expiration', 'applicant_address_id_type'];

Color _stageColor(String stage) => switch (stage) {
      'review' => kAlertColor,
      'update' || 'missing' => Colors.orange.shade800,
      'ready' => Colors.blue.shade700,
      'done' => Colors.green.shade700,
      _ => Colors.grey.shade600,
    };

/// Mailbox customers (AJCore-RA), like AJOps' CMRA: what is missing, and photos of their documents.
class CmraScreen extends ConsumerStatefulWidget {
  const CmraScreen({super.key});

  @override
  ConsumerState<CmraScreen> createState() => _CmraScreenState();
}

class _CmraScreenState extends ConsumerState<CmraScreen> {
  final _search = TextEditingController();
  String _view = 'all';

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.invalidate(mailboxesProvider));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(mailboxesProvider);
    ref.invalidate(countsProvider);
    try {
      await ref.read(mailboxesProvider.future);
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const AjAppBarTitle('CMRA')),
      body: AsyncBody(value: ref.watch(mailboxesProvider), onRetry: () => ref.invalidate(mailboxesProvider), builder: _list),
    );
  }

  Widget _list(List<Map<String, dynamic>> rows) {
    bool inView(Map<String, dynamic> m, String view) => switch (view) {
          'all' => true,
          'id' => m['id_expired'] == true || m['id_expiring_soon'] == true,
          _ => m['stage'] == view,
        };
    int count(String view) => rows.where((m) => inView(m, view)).length;
    final q = _search.text.trim().toLowerCase();
    final shown = rows.where((m) => q.isEmpty ? inView(m, _view) : '${m['name']} ${m['pmb']}'.toLowerCase().contains(q)).toList();
    final expired = rows.any((m) => m['id_expired'] == true);

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: TabSearchField(controller: _search, hint: 'Search customer or PMB…', onChanged: () => setState(() {})),
      ),
      FilterTiles(
        selected: q.isEmpty ? _view : '',
        onSelect: (v) => setState(() {
          _view = v;
          _search.clear();
        }),
        tiles: [
          FilterTile('all', 'Mailboxes', '${rows.length}'),
          FilterTile('review', 'To review', '${count('review')}', alert: count('review') > 0),
          FilterTile('missing', 'Information missing', '${count('missing')}'),
          FilterTile('id', 'ID expired or 60 days', '${count('id')}', alert: expired),
          FilterTile('update', 'Update at USPS', '${count('update')}', alert: count('update') > 0),
          FilterTile('ready', 'Ready for USPS', '${count('ready')}'),
        ],
      ),
      const SizedBox(height: 6),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: shown.isEmpty
              ? ListView(children: const [SizedBox(height: 60), EmptyState(icon: Icons.markunread_mailbox_outlined, title: 'No mailboxes here')])
              : ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 28),
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _MailboxCard(
                    m: shown[i],
                    onTap: () async {
                      await showDetailSheet<void>(context, (_, scroll) => _MailboxSheet(id: _s(shown[i]['customer_id']), scroll: scroll), size: 0.85);
                      if (mounted) _refresh();
                    },
                  ),
                ),
        ),
      ),
    ]);
  }
}

class _MailboxCard extends StatelessWidget {
  final Map<String, dynamic> m;
  final VoidCallback onTap;
  const _MailboxCard({required this.m, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final missing = [for (final x in m['missing'] as List? ?? const []) _s(x)];
    final pmb = _s(m['pmb']);
    final expires = _day(_s(m['id_expires']));
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(_s(m['name']), style: const TextStyle(fontWeight: FontWeight.w700))),
              Text(pmb.isEmpty ? 'No PMB' : 'PMB ${pmb.replaceFirst(RegExp(r'^\s*pmb[\s#:.-]*', caseSensitive: false), '')}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            ]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: [
              Pill(_s(m['stage_label']), _stageColor(_s(m['stage']))),
              if (m['id_expired'] == true) Pill('ID expired $expires', kAlertColor) else if (m['id_expiring_soon'] == true) Pill('ID expires $expires', Colors.orange.shade800),
            ]),
            if (missing.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Missing: ${missing.join(', ')}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
          ]),
        ),
      ),
    );
  }
}

class _MailboxSheet extends StatefulWidget {
  final String id;
  final ScrollController scroll;
  const _MailboxSheet({required this.id, required this.scroll});

  @override
  State<_MailboxSheet> createState() => _MailboxSheetState();
}

class _MailboxSheetState extends State<_MailboxSheet> {
  Map<String, dynamic>? _record;
  String? _email;
  String? _error;

  /// What was typed or picked here, by field; only these change when saving.
  final _edits = <String, String>{};
  bool _reviewed = false;

  /// Document being uploaded, 'save' while saving, '' when idle.
  String _busy = '';

  String get _url => '$_path/${Uri.encodeComponent(widget.id)}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>> _fetch() async => Map<String, dynamic>.from((await ApiClient.instance.dio.get(_url)).data as Map);

  Future<void> _load() async {
    try {
      final record = await _fetch();
      if (mounted) {
        setState(() {
          _record = record;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  static Iterable<Map> _fields(Map record) => [for (final section in record['sections'] as List? ?? const []) ...((section as Map)['fields'] as List).cast<Map>()];
  List<Map> get _documents => (_record?['documents'] as List? ?? const []).cast<Map>();

  Future<void> _add(String column, String source) async {
    final paths = <String>[];
    if (source == 'camera') {
      final photo = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 85);
      if (photo != null) paths.add(photo.path);
    } else if (source == 'photos') {
      paths.addAll((await ImagePicker().pickMultiImage(imageQuality: 85)).map((p) => p.path));
    } else {
      final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png']);
      paths.addAll(files.map((f) => f.path).whereType<String>());
    }
    if (paths.isEmpty || !mounted) return;
    setState(() => _busy = column);
    var done = 0;
    try {
      final email = _email ??= (await OpsApi.instance.getCustomerDetail(widget.id)).customer.email;
      if (email.isEmpty) throw const ApiException(statusCode: 0, message: 'This customer has no email, so a document cannot be filed for them.');
      for (final path in paths) {
        await OpsApi.instance.createFile(filePath: path, category: _categories[column], assignedEmails: email);
        done++;
      }
      // A new ID clears what was typed from the old one.
      if (column == 'id_file_id') _edits.removeWhere((key, _) => key.contains('_photo_id_'));
      if (column == 'address_proof_file_id') _edits.remove('applicant_address_id_type');
      _reviewed = false;
      await _load();
      if (!mounted) return;
      final attached = _documents.where((d) => d['column'] == column).any((d) => (d['current_id'] as num? ?? 0) > 0);
      toast(context, attached ? 'Filed.' : 'Saved in Files, but not linked to this mailbox. Pick it in AJOps > CMRA.');
    } catch (e) {
      if (mounted) toast(context, '${done > 0 ? '$done of ${paths.length} filed. ' : ''}${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _busy = '');
    }
  }

  Future<void> _save() async {
    setState(() => _busy = 'save');
    try {
      // The server replaces the whole form, so send it as it is now plus the changes made here.
      final now = await _fetch();
      final mailbox = now['mailbox'] as Map;
      await ApiClient.instance.dio.post(_url, data: {
        'fields': {for (final f in _fields(now)) _s(f['key']): _s(f['value']), ..._edits},
        'form_1583_status': mailbox['form_1583_status'],
        'form_1583_date': mailbox['form_1583_date'],
        // What was on screen, so a file that came in meanwhile still has to be checked.
        if (_reviewed) 'reviewed': {for (final d in _documents) _s(d['column']): d['current_id']},
      });
      _edits.clear();
      _reviewed = false;
      await _load();
      if (mounted) toast(context, 'Saved.');
    } catch (e) {
      if (mounted) toast(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = _record;
    if (record == null) return _error != null ? ErrorState(message: _error!, onRetry: _load) : const AjLoadingIndicator();
    final mailbox = record['mailbox'] as Map;
    final missing = [for (final x in mailbox['missing'] as List? ?? const []) _s(x)];
    final fields = {for (final f in _fields(record)) _s(f['key']): f};
    final toReview = _documents.any((d) => d['reviewed'] != true);
    final idle = _busy.isEmpty;

    return ListView(controller: widget.scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(_s(mailbox['name']), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
        Pill(_s(mailbox['stage_label']), _stageColor(_s(mailbox['stage']))),
      ]),
      const SizedBox(height: 4),
      DetailRow('PMB', _s(mailbox['pmb'])),
      DetailRow('Missing', missing.join(', ')),
      DetailRow('Entered at USPS', _day(_s(mailbox['usps_date']))),
      const SectionTitle('Documents'),
      for (final d in _documents) _document(d, idle),
      const SectionTitle('Read from the documents'),
      for (final key in _idFields)
        if (fields[key] != null) Padding(padding: const EdgeInsets.only(top: 10), child: _field(fields[key]!)),
      if (toReview)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('Documents reviewed'),
          value: _reviewed,
          onChanged: idle ? (v) => setState(() => _reviewed = v == true) : null,
        )
      else
        const SizedBox(height: 14),
      FilledButton(onPressed: idle && (_edits.isNotEmpty || _reviewed) ? _save : null, child: Text(_busy == 'save' ? 'Saving…' : 'Save')),
    ]);
  }

  Widget _document(Map d, bool idle) {
    final column = _s(d['column']);
    final files = (d['files'] as List? ?? const []).cast<Map>();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Row(children: [
              Flexible(child: Text(_s(d['label']), style: const TextStyle(fontWeight: FontWeight.w700))),
              const SizedBox(width: 6),
              if (files.isEmpty) Pill('None', Colors.grey.shade600) else if (d['reviewed'] != true) Pill('New', kAlertColor),
            ]),
          ),
          if (_busy == column)
            const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
          else ...[
            IconButton(tooltip: 'Take photo', onPressed: idle ? () => _add(column, 'camera') : null, icon: const Icon(Icons.photo_camera_rounded)),
            IconButton(tooltip: 'From photos', onPressed: idle ? () => _add(column, 'photos') : null, icon: const Icon(Icons.photo_library_outlined)),
            IconButton(tooltip: 'From files', onPressed: idle ? () => _add(column, 'files') : null, icon: const Icon(Icons.attach_file_rounded)),
          ],
        ]),
        for (final f in files)
          InkWell(
            onTap: _s(f['url']).isEmpty ? null : () => openUrl(context, Uri.parse(_s(f['url']))),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text('${_s(f['title'])} ↗', style: TextStyle(fontSize: 13, color: f['old'] == true ? Colors.grey : Theme.of(context).colorScheme.primary)),
            ),
          ),
      ]),
    );
  }

  Widget _field(Map f) {
    final key = _s(f['key']);
    final value = _edits[key] ?? _s(f['value']);
    final label = _s(f['label']).replaceFirst('Applicant ', '');
    void set(String v) => setState(() => v == _s(f['value']) ? _edits.remove(key) : _edits[key] = v);
    if (f['type'] == 'date') return DateField(label: label, value: value, clearable: true, onChanged: set);
    if (f['type'] == 'select') {
      final options = [for (final o in f['options'] as List? ?? const []) _s(o)];
      return DropdownButtonFormField<String>(
        key: ValueKey('$key:${f['value']}'),
        initialValue: options.contains(value) ? value : null,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, isDense: true),
        items: [for (final o in options) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
        onChanged: (v) => set(v ?? ''),
      );
    }
    return TextFormField(
      key: ValueKey('$key:${f['value']}'),
      initialValue: value,
      autocorrect: false,
      textCapitalization: TextCapitalization.characters,
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (v) => set(v.trim()),
    );
  }
}
