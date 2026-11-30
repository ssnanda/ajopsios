import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/api/ops_api.dart';
import '../../../core/models/customer_model.dart';
import '../../../core/models/lead_model.dart';
import '../../../core/utils/error_utils.dart';
import 'leads_provider.dart';

class LeadDetailState {
  final Lead lead;
  final bool busy;

  const LeadDetailState({required this.lead, this.busy = false});

  LeadDetailState copyWith({Lead? lead, bool? busy}) =>
      LeadDetailState(lead: lead ?? this.lead, busy: busy ?? this.busy);
}

/// Starts from the Lead the list screen already has (GET /ops/leads), then loads
/// GET /ops/leads/{id} in the background for all_fields (Additional Fields section).
class LeadDetailNotifier extends StateNotifier<LeadDetailState> {
  LeadDetailNotifier(this._ref, Lead initial)
    : super(LeadDetailState(lead: initial)) {
    _loadFull();
  }

  Future<void> _loadFull() async {
    try {
      final full = await _api.getLead(state.lead.id);
      if (mounted) state = state.copyWith(lead: full);
    } catch (_) {
      // Non-fatal: the list-row data is already showing.
    }
  }

  final Ref _ref;
  final _api = OpsApi.instance;

  /// Reloads the lead (notes included), e.g. after an email/text was sent from the compose sheet.
  Future<void> refresh() => _loadFull();

  Future<String?> addNote(String note) => _run(() async {
    await _api.addLeadNote(state.lead.id, note);
    final refreshed = await _api.getLead(state.lead.id);
    state = state.copyWith(lead: refreshed);
  });

  Future<String?> updateLead({
    String? name,
    String? email,
    String? phone,
    String? company,
    String? source,
    String? notes,
    String? siteUuid,
  }) => _run(() async {
    await _api.updateLead(
      state.lead.id,
      name: name,
      email: email,
      phone: phone,
      company: company,
      source: source,
      notes: notes,
      siteUuid: siteUuid,
    );
    state = state.copyWith(lead: await _api.getLead(state.lead.id));
  });

  Future<String?> setStage(
    String leadStatus, {
    String? stripeCustomerId,
    String? followUpAt,
    String? nonStripeCustomerName,
    RentecTenant? rentecTenant,
    String? tourAt,
    String? note,
  }) => _run(() async {
    await _api.setLeadPipelineStatus(
      state.lead.id,
      leadStatus,
      stripeCustomerId: stripeCustomerId,
      followUpAt: followUpAt,
      nonStripeCustomerName: nonStripeCustomerName,
      rentecTenant: rentecTenant,
      tourAt: tourAt,
      note: note,
    );
    final refreshed = await _api.getLead(state.lead.id);
    if (refreshed.leadStatus != leadStatus) {
      throw StateError(
        'AJCore returned ${refreshed.leadStatus} after saving $leadStatus.',
      );
    }
    state = state.copyWith(lead: refreshed);
  });

  /// Unlike _run()'s other actions, there's no updated lead to patch the list cache with — the
  /// row is gone — so this calls leadsProvider's removeLead() directly and lets the caller (the
  /// detail screen) decide what to do on success, typically popping back to the list.
  Future<String?> deleteLead() async {
    state = state.copyWith(busy: true);
    try {
      await _api.deleteLead(state.lead.id);
      _ref.read(leadsProvider.notifier).removeLead(state.lead.id);
      return null;
    } catch (e) {
      state = state.copyWith(busy: false);
      return friendlyError(e);
    }
  }

  /// Result carries the IP-block summary (for the caller's snackbar) alongside the friendly error
  /// string _run() normally returns alone — reuses _run() for the busy/patch-cache/error plumbing
  /// by stashing the result in a local var the inner closure captures.
  Future<(String? error, MarkSpamResult? result)> markSpam() async {
    MarkSpamResult? result;
    final err = await _run(() async {
      result = await _api.markLeadSpam(state.lead.id);
      final refreshed = await _api.getLead(state.lead.id);
      state = state.copyWith(lead: refreshed);
    });
    return (err, result);
  }

  Future<String?> _run(Future<void> Function() action) async {
    state = state.copyWith(busy: true);
    try {
      await action();
      state = state.copyWith(busy: false);
      // Keep the Leads list screen's cached copy in sync — it's a separate provider that
      // otherwise wouldn't hear about this change until the next manual pull-to-refresh.
      _ref.read(leadsProvider.notifier).patchLead(state.lead);
      return null;
    } catch (e) {
      state = state.copyWith(busy: false);
      return friendlyError(e);
    }
  }
}

final leadDetailProvider = StateNotifierProvider.autoDispose
    .family<LeadDetailNotifier, LeadDetailState, Lead>(
      (ref, lead) => LeadDetailNotifier(ref, lead),
    );
