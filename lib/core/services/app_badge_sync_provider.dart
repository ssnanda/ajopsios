import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../api/ops_api.dart';
import 'notification_service.dart';

const _badgeSyncInterval = Duration(seconds: 30);

/// Keeps the home-screen app icon badge at Requests needing action + Leases ending
/// (the dashboard's two numbers: /ops/summary and /ops/counts 'leases'). Chat keeps
/// its own badge on the Chat tab and its push notifications. Wired into ShellScreen (watched continuously, not
/// tied to any one tab) so it runs regardless of which screen is showing, same
/// lifetime pattern as chatListProvider's own polling there.
class AppBadgeSyncNotifier {
  AppBadgeSyncNotifier() {
    _sync();
    _timer = Timer.periodic(_badgeSyncInterval, (_) => _sync());
  }

  Timer? _timer;

  Future<void> _sync() async {
    try {
      final summary = await OpsApi.instance.getSummary();
      // Sites without Rentec have no 'leases' count: only the requests then.
      final counts = await OpsApi.instance.getCounts().catchError((_) => const <String, int>{});
      final count = summary.serviceRequestsNeedsAction + (counts['leases'] ?? 0);
      await NotificationService.instance.setBadgeCount(count);
    } catch (_) {
      // Best-effort — skip this tick rather than surface a failure anywhere.
    }
  }

  void dispose() {
    _timer?.cancel();
  }
}

final appBadgeSyncProvider = Provider.autoDispose<AppBadgeSyncNotifier>((ref) {
  final notifier = AppBadgeSyncNotifier();
  ref.onDispose(notifier.dispose);
  return notifier;
});
