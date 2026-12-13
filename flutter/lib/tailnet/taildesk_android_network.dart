import 'dart:async';
import 'dart:io';

import 'tailscale_status.dart' show isTailnetAddress, taildeskPeerAddress;

const kTaildeskPort = 21118;

enum TaildeskLinkLevel { good, fair, poor, timeout, unreachable }

/// Result of opening a TCP connection to a computer's TailDesk port.
///
/// The host only replaces an older session from the same address after a
/// successful login, so a bare connect never interrupts a running session.
class TaildeskProbe {
  final Duration? latency;
  final bool _timedOut;

  const TaildeskProbe(this.latency) : _timedOut = false;
  const TaildeskProbe.unreachable() : this(null);
  const TaildeskProbe.timeout()
      : latency = null,
        _timedOut = true;

  bool get reachable => latency != null;

  TaildeskLinkLevel get level {
    final ms = latency?.inMilliseconds;
    if (ms == null) {
      return _timedOut
          ? TaildeskLinkLevel.timeout
          : TaildeskLinkLevel.unreachable;
    }
    if (ms < 30) return TaildeskLinkLevel.good;
    if (ms < 80) return TaildeskLinkLevel.fair;
    return TaildeskLinkLevel.poor;
  }

  String get label => latency == null
      ? (_timedOut ? '响应慢' : '连不上')
      : '${latency!.inMilliseconds} ms';
}

Future<TaildeskProbe> probeTaildesk(
  String address, {
  int port = kTaildeskPort,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final watch = Stopwatch()..start();
  try {
    final socket = await Socket.connect(address, port, timeout: timeout);
    watch.stop();
    socket.destroy();
    return TaildeskProbe(watch.elapsed);
  } on SocketException catch (e) {
    // Socket.connect's deadline throws SocketException on the Dart VM.
    if (e.message.startsWith('Connection timed out') ||
        e.osError?.errorCode == 110) {
      return const TaildeskProbe.timeout();
    }
    return const TaildeskProbe.unreachable();
  } on TimeoutException {
    return const TaildeskProbe.timeout();
  }
}

typedef TaildeskLookup = Future<List<InternetAddress>> Function(String host);

Future<List<InternetAddress>> _systemLookup(String host) =>
    InternetAddress.lookup(host, type: InternetAddressType.IPv4);

/// Accepts a Tailscale IPv4 address or a Tailscale device name such as
/// `ly-1` / `ly-1.tailnet.ts.net` and returns the computer's 100.x address.
Future<String?> resolveTaildeskTarget(String input,
    {TaildeskLookup lookup = _systemLookup}) async {
  final value = input.trim();
  final direct = taildeskPeerAddress(value);
  if (direct != null) return direct;
  // Names need at least one letter, so numeric RustDesk IDs and other IPv4
  // networks are rejected without a DNS query.
  if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$').hasMatch(value) ||
      !RegExp(r'[A-Za-z]').hasMatch(value)) {
    return null;
  }
  try {
    final addresses = await lookup(value).timeout(const Duration(seconds: 3));
    for (final address in addresses) {
      if (address.type == InternetAddressType.IPv4 &&
          isTailnetAddress(address.address)) {
        return address.address;
      }
    }
  } catch (_) {}
  return null;
}

final _directFailure =
    RegExp(r'^Failed to connect to (\d{1,3}(?:\.\d{1,3}){3}):21118(?:: (.+))?$', caseSensitive: false);

// Match complete transport diagnostics. Business-level close reasons can
// contain the same words (for example, "Closed manually by the peer").
final _networkError = RegExp(
  r'^(?:(?:connection |socket |operation )?(?:reset|aborted|closed|timed out)|'
  r'(?:connection )?reset by (?:the )?peer|connection closed by peer|broken pipe|forcibly closed|'
  r'(?:an existing )?connection was forcibly closed by the remote host|'
  r'(?:an established )?connection was aborted by the software in your host machine|'
  r'software caused connection abort|unexpected eof|early eof|'
  r'network is unreachable|no route to host|connection refused|'
  r'timeout|deadline has elapsed)(?:\.?\s*\(os error \d+\))?\.?$',
  caseSensitive: false,
);

bool isTaildeskReconnectableError(String type, String title, String text,
    {String peerId = ''}) {
  if (type != 'error' || title != 'Connection Error') return false;
  final diagnostic =
      text.trim().replaceFirst(RegExp(r': Please try later$'), '');
  final address = taildeskPeerAddress(peerId);
  final match = _directFailure.firstMatch(diagnostic);
  if (match != null) {
    final target = match[1]!;
    final cause = match[2];
    return isTailnetAddress(target) &&
        (peerId.isEmpty || address == target) &&
        (cause == null || _networkError.hasMatch(cause));
  }
  return address != null && _networkError.hasMatch(diagnostic);
}
