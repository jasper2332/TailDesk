import 'dart:async';
import 'dart:io';

import 'tailscale_status.dart' show isTailnetAddress;

const kTaildeskPort = 21118;

enum TaildeskLinkLevel { good, fair, poor, unreachable }

/// Result of opening a TCP connection to a computer's TailDesk port.
///
/// The host only replaces an older session from the same address after a
/// successful login, so a bare connect never interrupts a running session.
class TaildeskProbe {
  final Duration? latency;

  const TaildeskProbe(this.latency);

  bool get reachable => latency != null;

  TaildeskLinkLevel get level {
    final ms = latency?.inMilliseconds;
    if (ms == null) return TaildeskLinkLevel.unreachable;
    if (ms < 30) return TaildeskLinkLevel.good;
    if (ms < 80) return TaildeskLinkLevel.fair;
    return TaildeskLinkLevel.poor;
  }

  String get label =>
      latency == null ? '连不上' : '${latency!.inMilliseconds} ms';
}

Future<TaildeskProbe> probeTaildesk(
  String address, {
  int port = kTaildeskPort,
  Duration timeout = const Duration(seconds: 3),
}) async {
  final watch = Stopwatch()..start();
  try {
    final socket = await Socket.connect(address, port, timeout: timeout);
    watch.stop();
    socket.destroy();
    return TaildeskProbe(watch.elapsed);
  } on SocketException {
    return const TaildeskProbe(null);
  } on TimeoutException {
    return const TaildeskProbe(null);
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
  if (isTailnetAddress(value)) return value;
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
    RegExp(r'^Failed to connect to (\d{1,3}(?:\.\d{1,3}){3}):21118\b');

/// A dropped TailDesk session whose reconnect cannot reach the computer yet,
/// typically while Tailscale is re-establishing after a network change.
bool isTaildeskReconnectableError(String type, String title, String text) {
  if (type != 'error' || title != 'Connection Error') return false;
  final match = _directFailure.firstMatch(text);
  return match != null && isTailnetAddress(match.group(1)!);
}
