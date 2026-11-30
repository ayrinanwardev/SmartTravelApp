import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// One server event: `{"type": "notification.created", "data": {...}}`.
class RealtimeEvent {
  const RealtimeEvent(this.type, this.data);

  final String type;
  final Map<String, dynamic> data;

  @override
  String toString() => 'RealtimeEvent($type)';
}

/// WebSocket connection to the backend (`/ws?token=<JWT>`), built for flaky mobile networks.
///
/// - **Reconnects** with exponential backoff plus jitter (≈1 s → 30 s), so a dead server isn't
///   hammered and clients don't all reconnect at the same moment after a restart.
/// - **Detects half-open sockets.** On a weak signal TCP often stops delivering data without
///   closing. The server answers every ping, so if nothing arrives for [idleTimeout] the socket
///   is presumed dead and replaced.
/// - **[reconnectNow]** skips the backoff wait — call it when the network comes back or the app
///   resumes. If the socket looks connected it is probed with a ping first.
/// - **Expired JWT:** stops instead of retrying forever and calls [onAuthExpired].
/// - **[reconnected]** fires after every reconnect (not the first connect), so callers can
///   re-fetch whatever events they may have missed while offline.
class RealtimeClient {
  RealtimeClient({
    required this.baseUrl,
    required this.token,
    this.onAuthExpired,
    this.pingInterval = const Duration(seconds: 25),
    Duration? idleTimeout,
    this.probeTimeout = const Duration(seconds: 8),
    this.initialBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(seconds: 30),
    Random? random,
  })  : idleTimeout = idleTimeout ?? pingInterval * 2 + const Duration(seconds: 10),
        _random = random ?? Random();

  final String baseUrl;

  /// Read on every (re)connect so a refreshed JWT is used.
  final String Function() token;

  /// Called (once) when the token has expired; the client stops itself first.
  final VoidCallback? onAuthExpired;

  final Duration pingInterval;

  /// No frame at all for this long ⇒ the connection is dead even if it never closed.
  final Duration idleTimeout;

  /// After [reconnectNow] on a seemingly open socket: how long to wait for any frame.
  final Duration probeTimeout;

  final Duration initialBackoff;
  final Duration maxBackoff;
  final Random _random;

  final _events = StreamController<RealtimeEvent>.broadcast();
  final _reconnected = StreamController<void>.broadcast();
  final connected = ValueNotifier<bool>(false);

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _ping;
  Timer? _idle;
  Timer? _retry;
  late Duration _backoff = initialBackoff;
  bool _stopped = true;
  bool _connecting = false;
  int _connections = 0;

  Stream<RealtimeEvent> get events => _events.stream;

  /// Fires after each successful reconnect (the first connect does not count).
  Stream<void> get reconnected => _reconnected.stream;

  /// Successful connects so far (for diagnostics and tests).
  int get connectionCount => _connections;

  Stream<RealtimeEvent> on(String type) => events.where((e) => e.type == type);

  Uri _uri(String jwt) {
    final base = Uri.parse(baseUrl);
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '/ws',
      queryParameters: {'token': jwt},
    );
  }

  void start() {
    if (!_stopped) return;
    _stopped = false;
    _connect();
  }

  /// Skip the backoff and connect now (network regained, app resumed).
  void reconnectNow() {
    if (_stopped) return;
    _backoff = initialBackoff;
    if (_channel != null) {
      // Looks connected, but after a network change it may be half-open: probe it.
      send({'type': 'ping'});
      _armIdle(probeTimeout);
      return;
    }
    if (_connecting) return;
    _retry?.cancel();
    _connect();
  }

  Future<void> _connect() async {
    if (_stopped || _connecting || _channel != null) return;
    final jwt = token();
    if (jwtExpired(jwt)) return _authExpired();
    _connecting = true;
    try {
      final channel = WebSocketChannel.connect(_uri(jwt));
      await channel.ready;
      if (_stopped) {
        await channel.sink.close();
        return;
      }
      _channel = channel;
      _backoff = initialBackoff;
      _connections++;
      connected.value = true;
      _sub = channel.stream.listen(_onFrame, onDone: _onClosed, onError: (_) => _onClosed(), cancelOnError: true);
      _ping = Timer.periodic(pingInterval, (_) => send({'type': 'ping'}));
      _armIdle(idleTimeout);
      debugPrint('[realtime] connected (#$_connections)');
      if (_connections > 1) _reconnected.add(null);
    } catch (e) {
      debugPrint('[realtime] connect failed: $e');
      // A handshake 401 looks like any other failure; the token's expiry tells them apart.
      if (jwtExpired(token())) return _authExpired();
      _scheduleRetry();
    } finally {
      _connecting = false;
    }
  }

  void _onFrame(dynamic frame) {
    _armIdle(idleTimeout); // any frame (pong included) proves the link is alive
    try {
      final json = jsonDecode(frame as String) as Map<String, dynamic>;
      final data = json['data'];
      _events.add(RealtimeEvent(json['type'] as String, data is Map<String, dynamic> ? data : const {}));
    } catch (e) {
      debugPrint('[realtime] bad frame: $e');
    }
  }

  void _armIdle(Duration timeout) {
    _idle?.cancel();
    _idle = Timer(timeout, _onIdle);
  }

  /// Nothing received for too long: drop the (probably half-open) socket and reconnect.
  void _onIdle() {
    final c = _channel;
    if (c == null) return;
    debugPrint('[realtime] no frames for a while — reconnecting');
    _cleanup(); // cancels the subscription first, so closing below doesn't trigger _onClosed
    c.sink.close().catchError((_) {});
    if (!_stopped) _scheduleRetry(immediate: true);
  }

  void _onClosed() {
    _cleanup();
    if (!_stopped) _scheduleRetry();
  }

  void _scheduleRetry({bool immediate = false}) {
    _retry?.cancel();
    final delay = immediate ? Duration.zero : jittered(_backoff, _random);
    _retry = Timer(delay, _connect);
    final next = _backoff * 2;
    _backoff = next > maxBackoff ? maxBackoff : next;
  }

  void _authExpired() {
    debugPrint('[realtime] token expired — stopping');
    stop();
    onAuthExpired?.call();
  }

  void _cleanup() {
    _ping?.cancel();
    _idle?.cancel();
    _sub?.cancel();
    _sub = null;
    _channel = null;
    connected.value = false;
  }

  /// Sends a JSON message if connected (dropped otherwise — callers re-send state on reconnect).
  void send(Map<String, dynamic> message) {
    final c = _channel;
    if (c == null) return;
    try {
      c.sink.add(jsonEncode(message));
    } catch (_) {}
  }

  Future<void> stop() async {
    _stopped = true;
    _retry?.cancel();
    final c = _channel;
    _cleanup();
    await c?.sink.close();
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
    await _reconnected.close();
    connected.dispose();
  }

  /// "Equal jitter": half the backoff is fixed, the other half random — spreads out
  /// reconnects after a server restart while keeping a minimum wait.
  @visibleForTesting
  static Duration jittered(Duration backoff, Random random) {
    final half = backoff.inMilliseconds ~/ 2;
    return Duration(milliseconds: half + random.nextInt(half + 1));
  }

  /// True if [jwt] is empty or its `exp` claim is in the past (with 30 s leeway for clock skew).
  /// A token that can't be decoded is left for the server to judge.
  static bool jwtExpired(String jwt, {DateTime? now}) {
    if (jwt.isEmpty) return true;
    final parts = jwt.split('.');
    if (parts.length != 3) return false;
    try {
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map<String, dynamic>;
      final exp = payload['exp'];
      if (exp is! num) return false;
      final expiry = DateTime.fromMillisecondsSinceEpoch(exp.toInt() * 1000, isUtc: true);
      return (now ?? DateTime.now()).toUtc().isAfter(expiry.subtract(const Duration(seconds: 30)));
    } catch (_) {
      return false;
    }
  }
}
