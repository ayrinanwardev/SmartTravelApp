import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// How long a connection attempt may take before it counts as failed (and is retried).
const realtimeConnectTimeout = Duration(seconds: 15);

WebSocketChannel connectRealtime(Uri uri, String token) => IOWebSocketChannel.connect(
      uri,
      headers: {'Authorization': 'Bearer $token'},
      connectTimeout: realtimeConnectTimeout,
    );
