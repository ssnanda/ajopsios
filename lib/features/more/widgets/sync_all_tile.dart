import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/api/ops_api.dart';
import '../../dashboard/providers/dashboard_provider.dart';

/// "Sync all" row for More. The sync runs on the server once triggered, so closing or killing the app
/// does not stop it; on the next open this row picks the run up again (AJCore's active_run).
/// While it runs, the trailing timer counts down from the average full sync and goes negative
/// ("-0:12") once this run takes longer than usual.
class SyncAllTile extends ConsumerStatefulWidget {
  const SyncAllTile({super.key});

  @override
  ConsumerState<SyncAllTile> createState() => _SyncAllTileState();
}

class _SyncAllTileState extends ConsumerState<SyncAllTile> {
  bool _running = false;
  DateTime? _started;
  int _avg = 0;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _resume();
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _resume() async {
    try {
      final t = await OpsApi.instance.getSyncTiming();
      if (!mounted) return;
      _avg = t.avgSeconds;
      if (t.activeRunKey != null && !_running) {
        await _follow(t.activeRunKey!, t.activeStarted ?? DateTime.now());
      }
    } catch (_) {/* no timing: the row still works */}
  }

  Future<void> _run() async {
    try {
      final runKey = await OpsApi.instance.triggerSync();
      await _follow(runKey, DateTime.now());
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sync failed: $e')));
      setState(() => _running = false);
    }
  }

  /// Polls until AJCore reports the run done (or 40 minutes pass, past its own 30-minute stale cutoff).
  Future<void> _follow(String runKey, DateTime started) async {
    setState(() {
      _running = true;
      _started = started;
    });
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    Map<String, dynamic> status = {'done': false};
    try {
      final deadline = started.add(const Duration(minutes: 40));
      while (mounted && status['done'] != true && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(seconds: 3));
        try {
          status = await OpsApi.instance.getSyncRunStatus(runKey);
        } catch (_) {/* network blip: try again */}
      }
      if (!mounted) return;
      final synced = status['records_synced'];
      final errors = (status['errors'] as List<dynamic>?) ?? const [];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          status['done'] == true
              ? (errors.isEmpty ? 'Sync complete${synced != null ? ' — $synced records' : ''}.' : 'Sync finished with ${errors.length} error(s).')
              : 'Sync is still running on the server.',
        ),
      ));
      ref.invalidate(dashboardProvider);
    } finally {
      _tick?.cancel();
      if (mounted) setState(() => _running = false);
    }
  }

  String _timer() {
    final elapsed = DateTime.now().difference(_started ?? DateTime.now()).inSeconds.clamp(0, 1 << 30);
    final left = _avg > 0 ? _avg - elapsed : elapsed;
    final abs = left.abs();
    final h = abs ~/ 3600, m = (abs % 3600) ~/ 60, s = abs % 60;
    final body = h > 0 ? '$h:${'$m'.padLeft(2, '0')}:${'$s'.padLeft(2, '0')}' : '$m:${'$s'.padLeft(2, '0')}';
    return (_avg > 0 && left < 0 ? '-' : '') + body;
  }

  @override
  Widget build(BuildContext context) {
    final over = _running && _avg > 0 && DateTime.now().difference(_started ?? DateTime.now()).inSeconds > _avg;
    return ListTile(
      leading: const Icon(Icons.sync_rounded),
      title: Text(_running ? 'Syncing…' : 'Sync all'),
      subtitle: _running ? Text(_avg > 0 ? 'Time left vs. usual · keeps running if you close the app' : 'Keeps running if you close the app') : null,
      trailing: _running
          ? Text(_timer(), style: TextStyle(fontFeatures: const [FontFeature.tabularFigures()], fontWeight: FontWeight.w700, color: over ? Colors.orange.shade700 : null))
          : null,
      onTap: _running ? null : _run,
    );
  }
}
