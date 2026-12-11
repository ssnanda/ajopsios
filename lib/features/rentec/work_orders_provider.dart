import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/utils/error_utils.dart';
import '../auth/providers/auth_provider.dart';
import 'rentec_api.dart';

class WorkOrdersState {
  final List<WorkOrder> all;
  final bool loading;
  final String? error;
  final String view; // 'open' (not Closed in Rentec), 'pay' (invoice Unpaid) or 'all'
  final String search;

  const WorkOrdersState({
    this.all = const [],
    this.loading = true,
    this.error,
    this.view = 'open',
    this.search = '',
  });

  WorkOrdersState copyWith({List<WorkOrder>? all, bool? loading, String? error, bool clearError = false, String? view, String? search}) =>
      WorkOrdersState(
        all: all ?? this.all,
        loading: loading ?? this.loading,
        error: clearError ? null : (error ?? this.error),
        view: view ?? this.view,
        search: search ?? this.search,
      );

  /// Open = not Closed in Rentec, whatever the invoice state (so Paid-but-open shows "Close WO").
  /// Needs payment = invoice still Unpaid (Closed ones too).
  static bool inView(WorkOrder w, String view) => switch (view) {
        'open' => !w.isClosed,
        'pay' => w.woStatus == 'UNPD',
        _ => true,
      };

  List<WorkOrder> get shown {
    final q = search.trim().toLowerCase();
    return all.where((w) {
      if (!inView(w, view)) return false;
      if (q.isEmpty) return true;
      return '${w.number} ${w.propertyRenter} ${w.address} ${w.renter} ${w.issue} ${w.assignedTo}'.toLowerCase().contains(q);
    }).toList();
  }

  int count(String view) => all.where((w) => inView(w, view)).length;
}

class WorkOrdersNotifier extends StateNotifier<WorkOrdersState> {
  WorkOrdersNotifier() : super(const WorkOrdersState());

  /// [refresh]: ask AJCore-RA to re-read Rentec instead of its synced copy (pull to refresh).
  Future<void> load({bool refresh = false}) async {
    state = state.copyWith(loading: state.all.isEmpty, clearError: true);
    try {
      final rows = await RentecApi.instance.workOrders(refresh: refresh);
      if (!mounted) return;
      state = state.copyWith(all: rows, loading: false);
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: friendlyError(e));
    }
  }

  void setView(String view) => state = state.copyWith(view: view);
  void setSearch(String q) => state = state.copyWith(search: q);
}

/// Kept alive (not autoDispose): reopening the screen shows the last list at once and refreshes it in the background.
/// Rebuilt when the signed-in site/account changes, so another site's list is never shown.
final workOrdersProvider = StateNotifierProvider<WorkOrdersNotifier, WorkOrdersState>((ref) {
  ref.watch(authProvider.select((a) => a.user));
  return WorkOrdersNotifier();
});
