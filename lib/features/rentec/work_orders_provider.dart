import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/utils/error_utils.dart';
import '../auth/providers/auth_provider.dart';
import 'rentec_api.dart';

class WorkOrdersState {
  final List<WorkOrder> all;
  final bool loading;
  final String? error;
  final String wo; // 'all' or NEW / INV / UNPD / PAID
  final Set<String> statuses; // Rentec statuses shown; Closed is off by default, like AJOps
  final String search;

  const WorkOrdersState({
    this.all = const [],
    this.loading = true,
    this.error,
    this.wo = 'all',
    this.statuses = const {'OpenU', 'OpenA', 'Parts', 'Work', 'Finalized'},
    this.search = '',
  });

  WorkOrdersState copyWith({List<WorkOrder>? all, bool? loading, String? error, bool clearError = false, String? wo, Set<String>? statuses, String? search}) =>
      WorkOrdersState(
        all: all ?? this.all,
        loading: loading ?? this.loading,
        error: clearError ? null : (error ?? this.error),
        wo: wo ?? this.wo,
        statuses: statuses ?? this.statuses,
        search: search ?? this.search,
      );

  List<WorkOrder> get shown {
    final q = search.trim().toLowerCase();
    return all.where((w) {
      if (!statuses.contains(w.status)) return false;
      if (wo != 'all' && w.woStatus != wo) return false;
      if (q.isEmpty) return true;
      return '${w.number} ${w.propertyRenter} ${w.address} ${w.renter} ${w.issue} ${w.assignedTo}'.toLowerCase().contains(q);
    }).toList();
  }

  int count(String woStatus) => all.where((w) => statuses.contains(w.status) && (woStatus == 'all' || w.woStatus == woStatus)).length;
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

  void setWo(String wo) => state = state.copyWith(wo: wo);
  void setSearch(String q) => state = state.copyWith(search: q);
  void toggleStatus(String s) {
    final next = {...state.statuses};
    if (!next.remove(s)) next.add(s);
    if (next.isNotEmpty) state = state.copyWith(statuses: next);
  }
}

/// Kept alive (not autoDispose): reopening the screen shows the last list at once and refreshes it in the background.
/// Rebuilt when the signed-in site/account changes, so another site's list is never shown.
final workOrdersProvider = StateNotifierProvider<WorkOrdersNotifier, WorkOrdersState>((ref) {
  ref.watch(authProvider.select((a) => a.user));
  return WorkOrdersNotifier();
});
