/// Opens the real-time WebSocket with the user's JWT.
///
/// Android, iOS and desktop send it in the `Authorization` header, so it never appears in a
/// URL that proxies and access logs record. Browsers cannot set headers on a WebSocket, so the
/// web build passes it as the `?token=` query parameter, which the server also accepts.
library;

export 'websocket_connect_io.dart' if (dart.library.js_interop) 'websocket_connect_web.dart';
