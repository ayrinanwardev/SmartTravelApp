// RealtimeClient against a real local WebSocket server, with short timings, to check how it
// behaves on a flaky mobile network: drops, half-open sockets, network regained, expired JWT.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_travel_app/core/network/realtime_client.dart';

/// A tiny stand-in for the backend's /ws endpoint.
class FakeServer {
  FakeServer._(this._server);

  final HttpServer _server;
  final sockets = <WebSocket>[];
  int connections = 0;

  /// When false the server accepts connections but never sends a frame (a half-open link).
  bool replies = true;

  /// What each handshake looked like: its URL and its Authorization header.
  final handshakes = <({Uri uri, String? authorization})>[];

  static Future<FakeServer> start() async {
    final s = FakeServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    s._server.listen((req) async {
      s.handshakes.add((uri: req.uri, authorization: req.headers.value(HttpHeaders.authorizationHeader)));
      final ws = await WebSocketTransformer.upgrade(req);
      s.connections++;
      s.sockets.add(ws);
      if (s.replies) ws.add(jsonEncode({'type': 'connected', 'data': {}}));
      ws.listen((msg) {
        final type = (jsonDecode(msg as String) as Map)['type'];
        if (s.replies && type == 'ping') ws.add(jsonEncode({'type': 'pong', 'data': {}}));
      });
    });
    return s;
  }

  String get url => 'http://${_server.address.host}:${_server.port}';

  Future<void> dropAll() async {
    for (final ws in sockets) {
      await ws.close();
    }
    sockets.clear();
  }

  Future<void> close() async {
    await dropAll();
    await _server.close(force: true);
  }
}

String jwt({required DateTime expires}) {
  String part(Map<String, Object> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part({'sub': 'demo@wanderly.app', 'exp': expires.millisecondsSinceEpoch ~/ 1000})}.sig';
}

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late FakeServer server;
  late String token;
  final clients = <RealtimeClient>[];

  RealtimeClient client({
    Duration ping = const Duration(seconds: 25),
    Duration? idle,
    Duration backoff = const Duration(milliseconds: 50),
    void Function()? onAuthExpired,
    String Function()? tokenFn,
  }) {
    final c = RealtimeClient(
      baseUrl: server.url,
      token: tokenFn ?? () => token,
      onAuthExpired: onAuthExpired,
      pingInterval: ping,
      idleTimeout: idle,
      probeTimeout: const Duration(milliseconds: 300),
      initialBackoff: backoff,
      maxBackoff: const Duration(seconds: 30),
      random: Random(1),
    );
    clients.add(c);
    return c;
  }

  setUp(() async {
    server = await FakeServer.start();
    token = jwt(expires: DateTime.now().add(const Duration(hours: 1)));
  });

  tearDown(() async {
    for (final c in clients) {
      await c.dispose();
    }
    clients.clear();
    await server.close();
  });

  test('sends the token in the Authorization header, never in the URL', () async {
    final c = client()..start();
    await until(() => c.connected.value);
    final handshake = server.handshakes.single;
    expect(handshake.authorization, 'Bearer $token');
    expect(handshake.uri.path, '/ws');
    expect(handshake.uri.query, isEmpty, reason: 'URLs end up in proxy and access logs');
  });

  test('reconnects after the server drops the connection and reports it', () async {
    final c = client()..start();
    var reconnects = 0;
    c.reconnected.listen((_) => reconnects++);
    await until(() => c.connected.value);
    expect(reconnects, 0, reason: 'the first connect is not a reconnect');

    await server.dropAll();
    await until(() => c.connectionCount == 2 && c.connected.value);
    await until(() => reconnects == 1);
  });

  test('replaces a half-open socket that stops delivering frames', () async {
    server.replies = false; // accepts, then silence — like a weak signal that never closes
    final c = client(ping: const Duration(milliseconds: 100), idle: const Duration(milliseconds: 400))..start();
    await until(() => c.connectionCount == 1);
    // No frame arrives within the idle timeout → the client gives up on it and reconnects.
    await until(() => c.connectionCount >= 2, timeout: const Duration(seconds: 3));
  });

  test('stays on a quiet but healthy connection (pongs keep it alive)', () async {
    final c = client(ping: const Duration(milliseconds: 100), idle: const Duration(milliseconds: 400))..start();
    await until(() => c.connected.value);
    await Future<void>.delayed(const Duration(milliseconds: 1200)); // 3× the idle timeout
    expect(c.connectionCount, 1);
    expect(c.connected.value, isTrue);
  });

  test('reconnectNow skips a long backoff once the network is back', () async {
    final c = client(backoff: const Duration(seconds: 20))..start();
    await until(() => c.connected.value);
    await server.dropAll();
    await until(() => !c.connected.value);
    // Without reconnectNow the next attempt would be 10–20 s away.
    final sw = Stopwatch()..start();
    c.reconnectNow();
    await until(() => c.connected.value, timeout: const Duration(seconds: 2));
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('reconnectNow on a silently dead socket probes it and reconnects', () async {
    final c = client()..start();
    await until(() => c.connected.value);
    server.replies = false; // the existing socket stops answering (pong never comes)
    c.reconnectNow();
    await until(() => c.connectionCount >= 2, timeout: const Duration(seconds: 2));
  });

  test('stops and reports an expired token instead of retrying forever', () async {
    var expired = 0;
    token = jwt(expires: DateTime.now().subtract(const Duration(minutes: 5)));
    final c = client(onAuthExpired: () => expired++)..start();
    await until(() => expired == 1);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.connections, 0);
    expect(expired, 1);
    expect(c.connected.value, isFalse);
  });

  group('helpers', () {
    test('jitter stays between half and all of the backoff', () {
      final r = Random(42);
      for (var i = 0; i < 200; i++) {
        final d = RealtimeClient.jittered(const Duration(seconds: 8), r);
        expect(d.inMilliseconds, inInclusiveRange(4000, 8000));
      }
    });

    test('jwtExpired reads the exp claim, with leeway, and leaves odd tokens to the server', () {
      final now = DateTime.utc(2026, 1, 1, 12);
      expect(RealtimeClient.jwtExpired(jwt(expires: now.add(const Duration(hours: 1))), now: now), isFalse);
      expect(RealtimeClient.jwtExpired(jwt(expires: now.subtract(const Duration(seconds: 1))), now: now), isTrue);
      expect(RealtimeClient.jwtExpired(jwt(expires: now.add(const Duration(seconds: 10))), now: now), isTrue,
          reason: 'within the 30 s clock-skew leeway');
      expect(RealtimeClient.jwtExpired(''), isTrue);
      expect(RealtimeClient.jwtExpired('not-a-jwt'), isFalse);
    });
  });
}
