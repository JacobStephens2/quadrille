import 'web_push_service.dart';

WebPushService createWebPushService() => _NoopWebPushService();

class _NoopWebPushService implements WebPushService {
  @override
  Future<void> scheduleRest({
    required String endpoint,
    required String accountId,
    required DateTime endsAt,
    required String title,
    required String body,
    bool Function()? stillOwned,
  }) async {}

  @override
  Future<void> cancel({required String endpoint}) async {}

  @override
  Future<void> removeSubscription({required String endpoint}) async {}
}
