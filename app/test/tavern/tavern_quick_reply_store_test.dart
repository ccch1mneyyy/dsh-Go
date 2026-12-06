import 'package:dsh_app/tavern/tavern_quick_replies.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('adding replies on first use preserves the saved list and call order', () async {
    SharedPreferences.setMockInitialValues({
      TavernQuickReplies.key: ['saved'],
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(tavernQuickRepliesProvider.notifier);
    await Future.wait([store.add('first'), store.add('second')]);

    const expected = ['saved', 'first', 'second'];
    expect(container.read(tavernQuickRepliesProvider), expected);
    expect((await SharedPreferences.getInstance()).getStringList(TavernQuickReplies.key), expected);
  });
}
