import 'dart:async';

import 'package:http/http.dart' as http;

final Expando<http.Client> _clients = Expando('shared http client');

/// The app's long-lived HTTP client.
///
/// `http.get()` and friends open a client for one request and close it, so on
/// mobile and desktop every API call paid for a new TCP and TLS handshake
/// (several round trips on a slow network). One kept-open client reuses the
/// connection. On the web the browser already pools connections.
///
/// Stored per zone because `http.runWithClient` overrides the client through
/// the zone; the running app has a single zone and so a single client.
http.Client sharedHttpClient() => _clients[Zone.current] ??= http.Client();
