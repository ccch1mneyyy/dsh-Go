import { pushService } from '@kit.PushKit';
import Want from '@ohos.app.ability.Want';
import { AbilityAware, AbilityPluginBinding, Any, FlutterPlugin, FlutterPluginBinding, MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

// Push Kit displays notification messages even without an application process.
// EntryAbility hands over both launch and new Wants; Dart checks the opaque
// binding against this installation's enabled, account-scoped subscriptions.
export default class HuaweiPushPlugin implements FlutterPlugin, AbilityAware {
  private static pending?: Map<string, string>;
  private static listening?: MethodChannel;
  private channel?: MethodChannel;
  private watching: boolean = false;
  private updated = (_token: string): void => { this.channel?.invokeMethod('tokenChanged', null); };

  static receive(want: Want): void {
    const args = want.parameters;
    if (!args) return;
    const binding = args['dshGoHost'];
    const id = args['dshGoSession'];
    const kind = args['dshGoKind'];
    if (typeof binding !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(binding) || typeof id !== 'string' ||
        !id.length || id.length > 200 || typeof kind !== 'string' || !['session', 'dsbot-bot', 'dsbot-room'].includes(kind)) return;
    const tap = new Map<string, string>([['binding', binding], ['sessionId', id], ['kind', kind]]);
    if (HuaweiPushPlugin.listening) HuaweiPushPlugin.listening.invokeMethod('tap', tap);
    else HuaweiPushPlugin.pending = tap;
  }

  getUniqueClassName(): string { return 'DshHuaweiPush'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'dsh/huawei-push');
    this.channel.setMethodCallHandler({ onMethodCall: (call: MethodCall, result: MethodResult): void => {
      if (call.method === 'listen') {
        HuaweiPushPlugin.listening = this.channel;
        result.success(HuaweiPushPlugin.pending ?? null);
        HuaweiPushPlugin.pending = undefined;
      } else if (call.method === 'unlisten') {
        if (HuaweiPushPlugin.listening === this.channel) HuaweiPushPlugin.listening = undefined;
        result.success(null);
      } else if (call.method === 'getToken' || call.method === 'deleteToken') {
        this.token(call.method).then((value: Any) => result.success(value)).catch((_error: Error) => {
          result.error('PUSH_TOKEN_UNAVAILABLE', 'Huawei Push Kit operation failed.', null);
        });
      } else result.notImplemented();
    } });
  }
  private async token(method: string): Promise<Any> {
    if (method === 'getToken') return await pushService.getToken();
    await pushService.deleteToken();
    return null;
  }
  onAttachedToAbility(binding: AbilityPluginBinding): void {
    try { pushService.on('tokenUpdate', binding.getAbility(), this.updated); this.watching = true; }
    catch (_) { /* Older SDKs only refresh the token on launch/resume. */ }
  }
  onDetachedFromAbility(): void {
    if (this.watching) {
      this.watching = false;
      pushService.off('tokenUpdate', this.updated);
    }
  }
  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.onDetachedFromAbility();
    if (HuaweiPushPlugin.listening === this.channel) HuaweiPushPlugin.listening = undefined;
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
  }
}
