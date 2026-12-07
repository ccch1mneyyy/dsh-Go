import 'dart:convert';

import 'carrier.dart';
import 'errors.dart';
import 'json.dart';
import 'session_api.dart';

/// Device subscriptions on the authenticated Host bridge. A remote transport
/// must explicitly implement this route before it can carry device tokens.
extension HuaweiPushApi on DshClient {
  Future<void> updateHuaweiPush({required String binding, String? token, List<String> kinds = const []}) async {
    final transport = carrier;
    if (transport is! DshHttpCarrier || transport.connection.cookie == null) {
      throw const DshRemoteException('PUSH_UNAVAILABLE', 'An authenticated HTTP Host is required');
    }
    final action = token == null ? 'unregister' : 'register';
    final response = await transport.connection.postBytes(
      '/dsh-go/v1/push/$action',
      utf8.encode(
        jsonEncode({
          'binding': binding,
          if (token != null) ...{'token': token, 'kinds': kinds},
        }),
      ),
      contentType: 'application/json',
      followRedirects: false,
      maxResponseBytes: 8192,
      timeout: const Duration(seconds: 8),
    );
    if (response.statusCode != 200) {
      final unavailable = [404, 405, 501, 503].contains(response.statusCode);
      throw DshRemoteException(unavailable ? 'PUSH_UNAVAILABLE' : 'PUSH_REFUSED', 'Host refused push subscription');
    }
    if (response.contentType != 'application/json' || asMap(tryDecodeJson(response.text))?['ok'] != true) {
      throw const DshProtocolException('Invalid push subscription acknowledgement');
    }
  }
}
