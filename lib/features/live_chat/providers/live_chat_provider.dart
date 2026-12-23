import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/api/ajops_api.dart';
import '../../../core/models/chat_session_model.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/error_utils.dart';

/// AJCore has no chat push/WebSocket channel reachable to this app (that
/// exists only between AJCore and AJOps' own Node server) — polling is the
/// only realtime option available directly against the REST API.
const _pollInterval = Duration(seconds: 10);

class ChatListState {
  final List<ChatSession> sessions;
  final bool loading;
  final String? error;
  final String statusFilter; // 'open' | 'all'

  const ChatListState({
    this.sessions = const [],
    this.loading = true,
    this.error,
    this.statusFilter = 'open',
  });

  ChatListState copyWith({
    List<ChatSession>? sessions,
    bool? loading,
    String? error,
    bool clearError = false,
    String? statusFilter,
  }) {
    return ChatListState(
      sessions: sessions ?? this.sessions,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      statusFilter: statusFilter ?? this.statusFilter,
    );
  }

  int get openCount => sessions.where((s) => s.isOpen).length;
}

class ChatListNotifier extends StateNotifier<ChatListState> {
  ChatListNotifier() : super(const ChatListState()) {
    load();
    _timer = Timer.periodic(_pollInterval, (_) => load(silent: true));
  }

  final _api = AjopsApi.instance;
  Timer? _timer;

  // Per-session lastMessageAt as of the previous poll, used to detect new
  // activity (a session whose lastMessageAt advanced, or a session that
  // wasn't in the list before) worth alerting on. Populated but not alerted
  // on during the very first load — otherwise every already-open chat at
  // app launch would fire a notification.
  final Map<String, String> _lastKnownMessageAt = {};
  bool _hasLoadedOnce = false;

  Future<void> load({bool silent = false}) async {
    if (!silent) state = state.copyWith(loading: true, clearError: true);
    try {
      final sessions = await _api.getChatSessions(
        status: state.statusFilter == 'all' ? null : state.statusFilter,
      );
      _detectNewActivityAndNotify(sessions);
      state = state.copyWith(
        sessions: sessions,
        loading: false,
        clearError: true,
      );
    } catch (e) {
      // Silent polling failures don't clobber a list that's already showing —
      // only surface the error state on an explicit/initial load.
      if (!silent) {
        state = state.copyWith(loading: false, error: friendlyError(e));
      }
    }
  }

  void _detectNewActivityAndNotify(List<ChatSession> sessions) {
    final changed = <ChatSession>[];
    for (final s in sessions) {
      if (!s.isOpen) continue;
      final key = '${s.siteDomain}:${s.id}';
      final previous = _lastKnownMessageAt[key];
      if (previous == null || previous != s.lastMessageAt) {
        changed.add(s);
      }
      _lastKnownMessageAt[key] = s.lastMessageAt;
    }

    if (_hasLoadedOnce && changed.isNotEmpty) {
      unawaited(_notifyVisitorMessages(changed));
    }
    _hasLoadedOnce = true;
  }

  /// Alerts only when the newest message is the visitor's (a staff or AI reply also moves
  /// lastMessageAt, and used to ring too), and shows what they wrote. A new chat whose messages
  /// can't be read still alerts, so nothing is dropped silently.
  Future<void> _notifyVisitorMessages(List<ChatSession> changed) async {
    final hits = <({ChatSession session, String text})>[];
    for (final s in changed.take(3)) {
      try {
        final messages = await _api.getChatMessages(s);
        if (messages.isEmpty) {
          hits.add((session: s, text: 'Started a chat'));
          continue;
        }
        final last = messages.last;
        if (last.senderType == 'visitor') hits.add((session: s, text: last.body.trim()));
      } catch (_) {
        hits.add((session: s, text: 'New message'));
      }
    }
    final extra = changed.length - changed.take(3).length;
    if (hits.isEmpty && extra == 0) return;
    if (hits.length == 1 && extra == 0) {
      final h = hits.first;
      await NotificationService.instance.showNewMessage(
        title: '💬 ${h.session.displayName}${h.session.siteLabel.isNotEmpty ? ' · ${h.session.siteLabel}' : ''}',
        body: h.text.isEmpty ? 'New message' : h.text,
        payload: '/live-chat/${h.session.id}?site=${Uri.encodeQueryComponent(h.session.siteDomain)}',
      );
      return;
    }
    await NotificationService.instance.showNewMessage(
      title: '💬 Live Chat: ${hits.length + extra} visitors waiting',
      body: hits.map((h) => '${h.session.displayName}: ${h.text}').join('\n'),
    );
  }

  void setStatusFilter(String value) {
    state = state.copyWith(statusFilter: value);
    load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

final chatListProvider =
    StateNotifierProvider.autoDispose<ChatListNotifier, ChatListState>(
      (ref) => ChatListNotifier(),
    );
