import 'dart:io';
import 'dart:typed_data';

import '../safety/clock.dart';

/// One answer from Clikgate's SDK API.
class HttpAnswer {
  const HttpAnswer(this.status, this.body, [this.etag]);

  final int status;
  final Uint8List body;
  final String? etag;
}

/// How a call's bytes travel. The real one is [IoTransport]; tests give a fake.
abstract class MessageTransport {
  /// Sends one request and reads its whole answer. Null when the call couldn't be made or finished: no network,
  /// an address that may not be called, an answer larger than [maxBytes], or a call that ran out of time.
  /// Never throws.
  Future<HttpAnswer?> send(String method, Uri address, Map<String, String> headers, List<int>? body, int maxBytes);
}

/// [MessageTransport] over the system's own HTTP client.
///
/// - `https` only. Plain `http` goes only to the phone itself, by its loopback address or the name `localhost`: a
///   developer's own server (on a simulator, or brought to the phone's own address by the developer tools), never
///   one on the network.
/// - No redirect is followed: an answer that sends the call elsewhere comes back as it is, for the caller to
///   refuse.
/// - Time limits for connecting, for every wait on the server, and for the call as a whole; a size limit on the
///   answer, after which nothing more is read.
class IoTransport implements MessageTransport {
  /// [connect]: how long connecting may take. [wait]: how long the server may stay silent.
  IoTransport({Duration connect = const Duration(seconds: 10), Duration wait = const Duration(seconds: 15)})
      : _connect = connect,
        _wait = wait;

  final Duration _connect;
  final Duration _wait;
  HttpClient? _client;

  /// True when [address] may be called at all.
  static bool reachable(Uri address) {
    final host = address.host.toLowerCase();
    if (host.isEmpty || address.userInfo.isNotEmpty) return false;
    return address.scheme == 'https' ||
        (address.scheme == 'http' &&
            (host == 'localhost' || host == 'localhost.' || (InternetAddress.tryParse(host)?.isLoopback ?? false)));
  }

  @override
  Future<HttpAnswer?> send(
      String method, Uri address, Map<String, String> headers, List<int>? body, int maxBytes) async {
    if (!reachable(address)) return null;
    // For the whole call: a server that answers a little at a time can't hold it for ever
    final deadline = Deadline(Deadline.call);
    HttpClientRequest? request;
    try {
      final client = _client ??= HttpClient()
        ..connectionTimeout = _connect
        // Kept open for longer than the longest interval between version checks (where the server allows it), so
        // a check reuses the connection instead of a new TLS handshake
        ..idleTimeout = const Duration(minutes: 16);
      request = await client.openUrl(method, address);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      // Sending the body is part of this wait, so it gets the time the whole call has
      final response = await request.close().timeout(Duration(microseconds: deadline.left));
      final bytes = BytesBuilder(copy: false);
      // Leaving this loop early stops listening to the answer, and that closes its connection
      await for (final chunk in response.timeout(_wait)) {
        deadline.check();
        if (response.contentLength > maxBytes || bytes.length + chunk.length > maxBytes) {
          throw const SocketException.closed();
        }
        bytes.add(chunk);
      }
      return HttpAnswer(response.statusCode, bytes.takeBytes(), response.headers.value(HttpHeaders.etagHeader));
    } catch (_) {
      // Whatever went wrong, the call is over. A request that hasn't been answered yet is given up
      request?.abort();
      return null;
    }
  }

  /// Lets go of every connection (the add-on went to sleep).
  void close() {
    _client?.close(force: true);
    _client = null;
  }
}
