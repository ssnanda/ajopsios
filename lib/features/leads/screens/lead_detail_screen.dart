import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/models/lead_model.dart';
import '../../../core/utils/timezone_utils.dart';
import '../../../core/widgets/customer_picker.dart';
import '../providers/lead_detail_provider.dart';
import '../widgets/lead_compose_sheet.dart';
import '../widgets/lead_status_stepper.dart';
import 'lead_edit_screen.dart';

/// Default outreach message — same wording as AJOps web's "Numbered Menu (Recommended)"
/// template (LeadsClient.tsx OUTREACH_TEMPLATES), so leads get identically-branded copy
/// regardless of which app staff text from.
String _defaultOutreachMessage(String firstName) {
  final name = firstName.trim().isEmpty ? 'there' : firstName.trim();
  return 'Hi $name! 👋 Thanks for reaching out to NC LLC Agents via https://ncllcagents.com/. '
      "Reply with a number and we'll point you the right way:\n\n"
      '1 - Registered Agent Services\n'
      '2 - Start a New LLC\n'
      '3 - Compliance, Filings, or an Existing LLC\n'
      '4 - Something Else / Talk to a Person';
}

String _firstName(String value) {
  final parts = value.trim().split(' ').where((part) => part.isNotEmpty);
  return parts.isEmpty ? '' : parts.first;
}

/// Google's "/u/N/" path segment (N = 0-based) selects which signed-in Google account a
/// multi-account link opens against — same convention Gmail/Drive/Calendar all use. Google Voice
/// was opening the primary account (index 0) instead of the business one; confirmed by hand
/// (testing https://voice.google.com/u/N/messages for N = 0..3 directly) that this device's
/// Google Voice account is index 1. If the signed-in account order on this device/app ever
/// changes, update this — there's no way to detect it from the URL side.
const int _googleVoiceAccountIndex = 1;

/// Text-only by design — no calling (see _launchGoogleVoiceText below). Google Voice has no
/// documented custom URL scheme (checked — unlike e.g. Slack's slack://, there's no
/// googlevoice://); voice.google.com/u/N/... is a universal link the app registers. Deliberately
/// app-only, no Safari fallback: LaunchMode.externalApplication lets iOS fall back to Safari
/// whenever it feels like it (often once a domain's been opened in Safari before, iOS just keeps
/// doing that instead of offering the app), and voice.google.com loaded in plain Safari without an
/// active session redirects to workspace.google.com instead of the real view — the exact "loads in
/// browser, bounces to workspace.google.com" bug report this works around. Falling back to that
/// broken path on failure would be worse than just saying so — better to tell the staff member
/// Google Voice didn't open than to silently dump them into that redirect.
/// LaunchMode.externalNonBrowserApplication is what actually enforces "non-browser app only,
/// refuse rather than fall back to Safari."
Future<bool> _launchGoogleVoiceUniversalLink(Uri uri) {
  return launchUrl(uri, mode: LaunchMode.externalNonBrowserApplication);
}

/// Google doesn't publish a documented "click to text" business widget (unlike calls, which have
/// an official .../calls?a=nc,+E164 format) — the .../messages?a=nc,+E164 compose-prefill variant
/// isn't a real registered universal link, which is why it always fell straight to Safari instead
/// of the app. Opening the bare Messages tab (no query string) is the one Google Voice link that
/// IS known to work — it lands staff in the right tab instead of the browser, at the cost of not
/// pre-addressing the recipient. The default outreach message is still copied to the clipboard so
/// it's one paste away once the compose box is open; the phone number itself is shown in the
/// confirmation snackbar below to search for since only one thing can live on the clipboard at a
/// time.
Future<void> _launchGoogleVoiceText(
  BuildContext context,
  String phone,
  String firstName,
) async {
  await Clipboard.setData(
    ClipboardData(text: _defaultOutreachMessage(firstName)),
  );
  final uri = Uri.parse(
    'https://voice.google.com/u/$_googleVoiceAccountIndex/messages',
  );
  final ok = await _launchGoogleVoiceUniversalLink(uri);
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        ok
            ? 'Message copied — paste it, then search $phone to start the text.'
            : 'Could not open Google Voice.',
      ),
    ),
  );
}

Future<void> _copyText(BuildContext context, String text, String what) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$what copied.')));
  }
}

Widget _copyButton(BuildContext context, String text, String what) =>
    IconButton(
      icon: const Icon(Icons.copy_outlined, size: 20),
      tooltip: 'Copy ${what.toLowerCase()}',
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 36),
      onPressed: () => _copyText(context, text, what),
    );

class LeadDetailScreen extends ConsumerStatefulWidget {
  final Lead lead;
  const LeadDetailScreen({super.key, required this.lead});

  @override
  ConsumerState<LeadDetailScreen> createState() => _LeadDetailScreenState();
}

class _LeadDetailScreenState extends ConsumerState<LeadDetailScreen> {
  final _noteCtrl = TextEditingController();

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() action) async {
    final err = await action();
    if (err != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }

  Future<void> _setStage(
    LeadDetailNotifier notifier,
    Lead lead,
    String stage,
  ) async {
    if (stage == 'customer') {
      final result = await pickCustomer(context, allowManualEntry: true);
      if (result == null || !mounted) return;
      await _run(
        () => notifier.setStage(
          'customer',
          stripeCustomerId: result.customer?.stripeCustomerId,
          nonStripeCustomerName: result.manualName,
          rentecTenant: result.rentecTenant,
        ),
      );
      return;
    }

    if (stage == 'future_follow_up') {
      final now = DateTime.now();
      // Prefill with the lead's existing follow-up date when editing one already set — showDatePicker
      // requires initialDate >= firstDate or it throws, so an overdue (past) existing date falls back
      // to today rather than crashing.
      final existing = DateTime.tryParse(lead.leadFollowUpAt);
      final initialDate = existing != null && !existing.isBefore(now)
          ? existing
          : now;
      final date = await showDatePicker(
        context: context,
        initialDate: initialDate,
        firstDate: now,
        lastDate: now.add(const Duration(days: 365)),
        helpText: 'When to follow up?',
      );
      if (date == null || !mounted) return;
      await _run(
        () => notifier.setStage(
          'future_follow_up',
          followUpAt: date.toIso8601String().split('T').first,
        ),
      );
      return;
    }

    // Tour Scheduled / Reschedule: pick date + time. AJCore logs "Tour scheduled" or
    // "Tour rescheduled" in the lead history.
    if (stage == 'tour' || stage == 'tour_reschedule') {
      final now = DateTime.now();
      final existing = DateTime.tryParse(lead.leadTourAt)?.toLocal();
      final date = await showDatePicker(
        context: context,
        initialDate: existing != null && !existing.isBefore(now)
            ? existing
            : now,
        firstDate: now.subtract(const Duration(days: 30)),
        lastDate: now.add(const Duration(days: 365)),
        helpText: 'Tour date',
      );
      if (date == null || !mounted) return;
      final time = await showTimePicker(
        context: context,
        initialTime: existing != null
            ? TimeOfDay.fromDateTime(existing)
            : const TimeOfDay(hour: 10, minute: 0),
        helpText: 'Tour time',
      );
      if (time == null || !mounted) return;
      String two(int n) => n.toString().padLeft(2, '0');
      final tourAt =
          '${date.year}-${two(date.month)}-${two(date.day)}T${two(time.hour)}:${two(time.minute)}';
      await _run(() => notifier.setStage('tour', tourAt: tourAt));
      return;
    }

    // Tour Complete: ask for tour notes; AJCore appends them to the
    // "Tour completed <date/time>" note.
    if (stage == 'tour_complete' && lead.leadStatus != 'tour_complete') {
      final notesCtrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Tour notes'),
          content: TextField(
            controller: notesCtrl,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              hintText: 'How did the tour go? Interest, objections, next step…',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Mark tour complete'),
            ),
          ],
        ),
      );
      final notes = notesCtrl.text.trim();
      notesCtrl.dispose();
      if (ok != true || !mounted) return;
      await _run(
        () => notifier.setStage(
          'tour_complete',
          note: notes.isEmpty ? null : notes,
        ),
      );
      return;
    }

    // Cancel Tour (button) or stepping back from Tour Scheduled to an earlier stage —
    // AJCore logs "Tour cancelled" and clears the tour date.
    const beforeTour = ['new', 'auto_reached', 'reached', 'engaged'];
    if (stage == 'tour_cancel' ||
        (lead.leadStatus == 'tour' && beforeTour.contains(stage))) {
      final target = stage == 'tour_cancel' ? 'engaged' : stage;
      final reasonCtrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Cancel this tour?'),
          content: TextField(
            controller: reasonCtrl,
            decoration: const InputDecoration(hintText: 'Reason (optional)'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Keep tour'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text(
                'Cancel tour',
                style: TextStyle(color: Colors.red),
              ),
            ),
          ],
        ),
      );
      final reason = reasonCtrl.text.trim();
      reasonCtrl.dispose();
      if (ok != true || !mounted) return;
      await _run(
        () => notifier.setStage(target, note: reason.isEmpty ? null : reason),
      );
      return;
    }

    await _run(() => notifier.setStage(stage));
  }

  Future<void> _deleteLead(LeadDetailNotifier notifier, Lead lead) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this lead?'),
        content: Text(
          '${lead.displayName} will be permanently deleted. This can\'t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final err = await notifier.deleteLead();
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    Navigator.of(context).pop();
  }

  /// Same confirm wording and IP-block outcome reporting as AJOps web's bulkMarkSpam() (just for
  /// one lead instead of a multi-select). Pops back to the list afterward — same reasoning as
  /// _deleteLead above: the lead no longer belongs in whatever view (typically Active) staff
  /// opened it from.
  Future<void> _markSpam(LeadDetailNotifier notifier, Lead lead) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mark as spam?'),
        content: Text(
          "${lead.displayName} will be hidden from Active (recoverable from the Spam view) "
          "and its IP address will be blocked on Cloudflare.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Mark Spam', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final (err, result) = await notifier.markSpam();
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    // Captured before popping — showSnackBar needs a live BuildContext, and this screen's own
    // context is about to be removed from the tree.
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(
      SnackBar(content: Text(result?.summary ?? 'Marked as spam.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(leadDetailProvider(widget.lead));
    final notifier = ref.read(leadDetailProvider(widget.lead).notifier);
    final lead = state.lead;

    return Scaffold(
      appBar: AppBar(
        title: Text(lead.displayName),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit Lead',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => LeadEditScreen(lead: lead)),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'More actions',
            enabled: !state.busy,
            onSelected: (value) {
              if (value == 'spam') _markSpam(notifier, lead);
              if (value == 'delete') _deleteLead(notifier, lead);
            },
            itemBuilder: (context) => [
              if (!lead.isSpam)
                const PopupMenuItem(
                  value: 'spam',
                  child: ListTile(
                    leading: Icon(Icons.report_outlined),
                    title: Text('Mark as spam'),
                  ),
                ),
              const PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.red,
                  ),
                  title: Text(
                    'Delete lead',
                    style: TextStyle(color: Colors.red),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _InfoCard(lead: lead),
          if (lead.email.isNotEmpty || lead.phone.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                if (lead.email.isNotEmpty)
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(
                        Icons.mark_email_unread_outlined,
                        size: 18,
                      ),
                      label: const Text('Draft email'),
                      onPressed: () async {
                        if (await showLeadComposeSheet(
                          context,
                          lead,
                          email: true,
                        )) {
                          await notifier.refresh();
                        }
                      },
                    ),
                  ),
                if (lead.email.isNotEmpty && lead.phone.isNotEmpty)
                  const SizedBox(width: 10),
                if (lead.phone.isNotEmpty)
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.sms_outlined, size: 18),
                      label: const Text('Draft text'),
                      onPressed: () async {
                        if (await showLeadComposeSheet(
                          context,
                          lead,
                          email: false,
                        )) {
                          await notifier.refresh();
                        }
                      },
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Text(
            'Lead status',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 8),
          LeadStatusStepper(
            lead: lead,
            busy: state.busy,
            onChange: (stage) => _setStage(notifier, lead, stage),
          ),
          _MessageAndFields(lead: lead),
          const SizedBox(height: 20),
          Text(
            'Notes',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 8),
          if (lead.notesList.isEmpty)
            Text('No notes yet.', style: TextStyle(color: Colors.grey.shade600))
          else
            ...lead.notesList.reversed.map(
              // newest first
              (n) => Card(
                elevation: 0,
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.note),
                      const SizedBox(height: 4),
                      Text(
                        '${n.authorName.isNotEmpty ? n.authorName : "Staff"} · ${formatSiteLocalDatetime(n.createdAt)}',
                        style: TextStyle(
                          fontSize: 11,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _noteCtrl,
                  decoration: const InputDecoration(
                    hintText: 'Add a note',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  minLines: 1,
                  maxLines: 3,
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                // AjTheme's FilledButtonThemeData sets minimumSize: Size.fromHeight(52), and
                // Size.fromHeight sets WIDTH to infinity, not just height (intentional for
                // full-width CTA buttons elsewhere). Left un-overridden here, that infinite-width
                // minimum fights this Row's finite space and the button (plus its Expanded
                // sibling) fails to lay out at all — the whole row silently disappears instead of
                // rendering, which is why this button was reported as not showing up on device.
                style: FilledButton.styleFrom(minimumSize: const Size(64, 44)),
                onPressed: state.busy
                    ? null
                    : () async {
                        final text = _noteCtrl.text.trim();
                        if (text.isEmpty) return;
                        _noteCtrl.clear();
                        await _run(() => notifier.addNote(text));
                      },
                child: const Text('Add'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final Lead lead;
  const _InfoCard({required this.lead});

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final chips = <Widget>[
      if (lead.siteLabel.isNotEmpty)
        _Chip(Icons.public_rounded, lead.siteLabel, Colors.blue.shade700),
      if (lead.formTitle.isNotEmpty)
        _Chip(
          Icons.description_outlined,
          lead.formTitle,
          Colors.purple.shade600,
        ),
      if (lead.createdAt.isNotEmpty)
        _Chip(
          Icons.schedule_outlined,
          formatSiteLocalDatetime(lead.createdAt),
          Colors.teal.shade700,
        ),
    ];
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (lead.company.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Icon(Icons.business_rounded, size: 18, color: primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        lead.company,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: primary,
                        ),
                      ),
                    ),
                    _copyButton(context, lead.company, 'Company name'),
                  ],
                ),
              ),
            if (lead.email.isNotEmpty)
              _Row(
                icon: Icons.email_outlined,
                text: lead.email,
                color: Colors.blue.shade700,
                onTap: () => launchUrl(Uri(scheme: 'mailto', path: lead.email)),
                trailing: _copyButton(context, lead.email, 'Email'),
              ),
            if (lead.phone.isNotEmpty)
              _PhoneRow(phone: lead.phone, firstName: _firstName(lead.name)),
            if (chips.isNotEmpty) ...[
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 6, children: chips),
            ],
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  const _Chip(this.icon, this.text, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Message + remaining form fields, with no section/field labels: short answers become colored
/// chips, long text goes in a plain card. Fields that merely repeat the contact card (name, email,
/// company, phone) or the message itself are dropped; Source/IP/Source URL are intentionally not
/// shown on mobile.
class _MessageAndFields extends StatelessWidget {
  final Lead lead;
  const _MessageAndFields({required this.lead});

  static const _palette = [
    Colors.deepOrange,
    Colors.indigo,
    Colors.pink,
    Colors.green,
    Colors.brown,
  ];

  @override
  Widget build(BuildContext context) {
    final message = lead.notes.trim();
    final shown = {
      lead.name,
      lead.email,
      lead.company,
      lead.phone,
      message,
    }.map((v) => v.trim().toLowerCase()).where((v) => v.isNotEmpty).toSet();
    final fields = lead.extraFields
        .where((f) => !shown.contains(f.value.trim().toLowerCase()))
        .toList();
    final shortFields = fields.where((f) => f.value.length <= 80).toList();
    final longTexts = <({String label, String value})>[
      if (message.isNotEmpty) (label: 'Message', value: message),
      ...fields
          .where((f) => f.value.length > 80 && f.value.trim() != message)
          .map((f) => (label: f.label, value: f.value.trim())),
    ];
    if (shortFields.isEmpty && longTexts.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (shortFields.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (int i = 0; i < shortFields.length; i++)
                    _Chip(
                      Icons.label_outline_rounded,
                      shortFields[i].label.isEmpty
                          ? shortFields[i].value
                          : '${shortFields[i].label}: ${shortFields[i].value}',
                      _palette[i % _palette.length].shade600,
                    ),
                ],
              ),
            ),
          for (final field in longTexts)
            Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: Colors.grey.shade200),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (field.label.isNotEmpty) ...[
                        Text(
                          field.label,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: 4),
                      ],
                      SelectableText(field.value),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PhoneRow extends StatelessWidget {
  final String phone;
  final String firstName;
  const _PhoneRow({required this.phone, required this.firstName});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(Icons.phone_outlined, size: 16, color: Colors.green.shade700),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              phone,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: Colors.green.shade800,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy_outlined, size: 22),
            tooltip: 'Copy phone number',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 40),
            onPressed: () => _copyText(context, phone, 'Phone number'),
          ),
          IconButton(
            icon: Icon(
              Icons.sms_outlined,
              size: 22,
              color: Colors.green.shade700,
            ),
            tooltip: 'Text via Google Voice',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 40),
            onPressed: () => _launchGoogleVoiceText(context, phone, firstName),
          ),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  final Color? color;
  final Widget? trailing;
  const _Row({
    required this.icon,
    required this.text,
    this.onTap,
    this.color,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color ?? Colors.grey.shade600),
          const SizedBox(width: 8),
          Expanded(
            child: onTap == null
                ? Text(text)
                : InkWell(
                    onTap: onTap,
                    child: Text(
                      text,
                      style: TextStyle(
                        color: color ?? Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
