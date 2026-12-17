import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../api/ajops_api.dart';
import '../utils/error_utils.dart';
import 'error_state.dart';
import 'loading_indicator.dart';

/// Pieces shared by the one-screen tabs (Tenants, Leases, CMRA, Guest Log, Reservations, Customers):
/// tiles and search on top, cards below, details in a sheet over the list.

final kAlertColor = Colors.red.shade700;

void toast(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// The list once loaded (also while it refreshes), else the spinner or the error.
class AsyncBody<T> extends StatelessWidget {
  final AsyncValue<T> value;
  final VoidCallback onRetry;
  final Widget Function(T data) builder;
  const AsyncBody({super.key, required this.value, required this.onRetry, required this.builder});

  @override
  Widget build(BuildContext context) {
    if (value.hasValue) return builder(value.requireValue);
    if (value.hasError) return ErrorState(message: friendlyError(value.error!), onRetry: onRetry);
    return const AjLoadingIndicator();
  }
}

class TabSearchField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final VoidCallback onChanged;
  const TabSearchField({super.key, required this.controller, required this.hint, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      textInputAction: TextInputAction.search,
      autocorrect: false,
      decoration: InputDecoration(
        hintText: hint,
        isDense: true,
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear_rounded),
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
              ),
      ),
      onChanged: (_) => onChanged(),
    );
  }
}

class FilterTile {
  final String key;
  final String label;
  final String value;
  final String? note;

  /// Red: something here is waiting.
  final bool alert;
  const FilterTile(this.key, this.label, this.value, {this.note, this.alert = false});
}

/// Square number tiles in one scrolling row; tapping one filters the list.
class FilterTiles extends StatelessWidget {
  final List<FilterTile> tiles;
  final String selected;
  final ValueChanged<String> onSelect;
  const FilterTiles({super.key, required this.tiles, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 92,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: tiles.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final t = tiles[i];
          final on = t.key == selected;
          final number = t.alert ? (Theme.of(context).brightness == Brightness.dark ? Colors.red.shade300 : kAlertColor) : scheme.onSurface;
          return SizedBox(
            width: 92,
            child: Material(
              color: on ? scheme.primary.withValues(alpha: 0.12) : Theme.of(context).cardTheme.color,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: on ? scheme.primary : scheme.outlineVariant, width: on ? 2 : 1),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => onSelect(t.key),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(t.value, maxLines: 1, style: TextStyle(fontSize: 22, height: 1.1, fontWeight: FontWeight.w800, color: number)),
                      if (t.note != null) Text(t.note!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: number)),
                      const SizedBox(height: 2),
                      Text(t.label, maxLines: t.note == null ? 2 : 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class ChipOption {
  final String key;
  final String label;

  /// Number after the label; null = none. Red when [alert].
  final int? count;
  final bool alert;
  const ChipOption(this.key, this.label, {this.count, this.alert = false});
}

/// One scrolling line of choices.
class ChipRow extends StatelessWidget {
  final List<ChipOption> options;
  final String selected;
  final ValueChanged<String> onSelect;
  const ChipRow({super.key, required this.options, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final o in options)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                visualDensity: VisualDensity.compact,
                showCheckmark: false,
                label: Text.rich(TextSpan(children: [
                  TextSpan(text: o.label),
                  if (o.count != null) TextSpan(text: '  ${o.count}', style: TextStyle(fontWeight: FontWeight.w800, color: o.alert && o.count! > 0 ? Colors.red : null)),
                ])),
                selected: selected == o.key,
                onSelected: (_) => onSelect(o.key),
              ),
            ),
        ],
      ),
    );
  }
}

class Pill extends StatelessWidget {
  final String text;
  final Color color;
  const Pill(this.text, this.color, {super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color)),
      );
}

class DetailRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;
  const DetailRow(this.label, this.value, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    if (value.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 104, child: Text(label, style: TextStyle(fontSize: 12, height: 1.6, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurfaceVariant))),
        Expanded(child: SelectableText(value, style: TextStyle(color: color, fontWeight: color == null ? null : FontWeight.w700))),
      ]),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
      );
}

/// Details over the list: no page change, swipe down to close.
Future<T?> showDetailSheet<T>(BuildContext context, Widget Function(BuildContext context, ScrollController scroll) builder, {double size = 0.7}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: DraggableScrollableSheet(expand: false, initialChildSize: size, minChildSize: 0.3, maxChildSize: 0.96, builder: builder),
    ),
  );
}

/// 7045551234 -> 704-555-1234; anything else as stored.
String dashPhone(String raw) {
  final d = raw.replaceAll(RegExp(r'\D'), '');
  final n = d.length == 11 && d.startsWith('1') ? d.substring(1) : d;
  return n.length == 10 ? '${n.substring(0, 3)}-${n.substring(3, 6)}-${n.substring(6)}' : raw.trim();
}

Future<void> openUrl(BuildContext context, Uri uri) async {
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {/* reported below */}
  if (!opened && context.mounted) toast(context, 'Could not open it on this phone.');
}

/// Call and Email use the phone's own apps. Text goes out from the office line, never from this phone's number.
/// Buttons without a number or address are left out.
class ContactButtons extends StatelessWidget {
  final String name;
  final String phone;
  final String email;
  final String address;

  /// Own way to text (Guest Log); default is the office line through AJPhone.
  final VoidCallback? onText;
  const ContactButtons({super.key, required this.name, this.phone = '', this.email = '', this.address = '', this.onText});

  @override
  Widget build(BuildContext context) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    Widget button(IconData icon, String label, VoidCallback onTap) => ActionChip(
          avatar: Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          label: Text(label),
          onPressed: onTap,
        );
    return Wrap(spacing: 8, children: [
      if (digits.length >= 7) ...[
        button(Icons.call_rounded, 'Call', () => openUrl(context, Uri(scheme: 'tel', path: digits))),
        button(Icons.sms_rounded, 'Text', onText ?? () => showTextSheet(context, name: name, phone: phone)),
      ],
      if (email.contains('@')) button(Icons.mail_rounded, 'Email', () => openUrl(context, Uri(scheme: 'mailto', path: email))),
      if (address.isNotEmpty) button(Icons.place_rounded, 'Map', () => openUrl(context, Uri.https('maps.apple.com', '/', {'q': address}))),
    ]);
  }
}

/// The AJPhone line staff already text leads from.
const _officeLine = '+19803252929';

Future<void> showTextSheet(BuildContext context, {required String name, required String phone, String from = '(980) 325-2929', Future<void> Function(String message)? send}) async {
  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _TextSheet(
      name: name,
      phone: phone,
      from: from,
      send: send ?? (message) async => AjopsApi.instance.post('/api/ajphone/send', {'to': phone, 'from': _officeLine, 'message': message}),
    ),
  );
  if (sent == true && context.mounted) toast(context, 'Text sent to $name.');
}

class _TextSheet extends StatefulWidget {
  final String name;
  final String phone;
  final String from;
  final Future<void> Function(String message) send;
  const _TextSheet({required this.name, required this.phone, required this.from, required this.send});

  @override
  State<_TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends State<_TextSheet> {
  final _body = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.send(_body.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(context).viewInsets.bottom + 16),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Text ${widget.name}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text('To ${dashPhone(widget.phone)} · from ${widget.from}', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        TextField(
          controller: _body,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Message'),
          onChanged: (_) => setState(() {}),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 12),
        FilledButton(onPressed: _sending || _body.text.trim().isEmpty ? null : _send, child: Text(_sending ? 'Sending…' : 'Send text')),
      ]),
    );
  }
}

/// A date that opens the calendar. [value] is "2026-12-18" or ''.
class DateField extends StatelessWidget {
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final DateTime? first;
  final DateTime? last;
  final bool clearable;
  const DateField({super.key, required this.label, required this.value, required this.onChanged, this.first, this.last, this.clearable = false});

  static String iso(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final picked = DateTime.tryParse(value);
    return InkWell(
      onTap: () async {
        final from = first ?? DateTime(2000), to = last ?? DateTime(2060);
        var start = picked ?? DateTime.now();
        if (start.isBefore(from)) start = from;
        if (start.isAfter(to)) start = to;
        final day = await showDatePicker(context: context, initialDate: start, firstDate: from, lastDate: to);
        if (day != null) onChanged(iso(day));
      },
      child: InputDecorator(
        isEmpty: picked == null,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          suffixIcon: clearable && picked != null ? IconButton(icon: const Icon(Icons.clear_rounded), onPressed: () => onChanged('')) : const Icon(Icons.calendar_today_rounded, size: 18),
        ),
        child: Text(picked == null ? '' : '${picked.month}/${picked.day}/${picked.year}'),
      ),
    );
  }
}
