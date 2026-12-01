import 'package:web_socket_channel/web_socket_channel.dart';

/// How long a connection attempt may take before it counts as failed (and is retried).
const realtimeConnectTimeout = Duration(seconds: 15);

/// Browsers can't send headers on a WebSocket handshake, so the token goes in the query.
/// The browser applies its own connect timeout.
WebSocketChannel connectRealtime(Uri uri, String token) =>
    WebSocketChannel.connect(uri.replace(queryParameters: {...uri.queryParameters, 'token': token}));
