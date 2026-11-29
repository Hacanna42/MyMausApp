import 'dart:io';

enum LinkPath {
  direct,
  tailscale,
  relay;

  static LinkPath forDirectAddress(Uri address) {
    if (address.host.endsWith('.ts.net')) return tailscale;
    final ip = InternetAddress.tryParse(address.host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return direct;
    final bytes = ip.rawAddress;
    return bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127
        ? tailscale
        : direct;
  }
}

enum LinkAttemptOutcome { connected, timedOut, rejected, failed }

typedef LinkAttempt = ({
  LinkPath path,
  LinkAttemptOutcome outcome,
  Duration elapsed,
});
