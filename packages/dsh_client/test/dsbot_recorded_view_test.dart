import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  const table = {
    'type': 'table',
    'columns': [
      {'key': 'status', 'label': 'Status'},
    ],
    'rows': [
      ['passed'],
    ],
  };
  test('historical show_view and closed view survive parsing; pending is not a recording', () {
    DsBotItem item(String kind, {bool pending = false}) => DsBotItem.fromJson({
      'kind': kind,
      'view': table,
      'title': 'Checks',
      'callId': 'q1',
      if (pending) 'pending': true,
    });
    expect(item('view').kind.name, 'recordedView');
    expect(item('closed').kind.name, 'recordedView');
    expect(item('view', pending: true).kind.name, isNot('recordedView'));
    expect(
      DsBotItem.fromJson({
        'kind': 'closed',
        'question': {'question': 'OK?'},
      }).kind.name,
      isNot('recordedView'),
    );
    expect(DsBotItem.fromJson({'kind': 'future', 'view': table}).kind, DsBotItemKind.unknown);
  });
  test('projection retains the payload and only deduplicates the same card occurrence', () {
    DsBotItem at(String id, int timestamp) =>
        DsBotItem.fromJson({'kind': 'view', 'callId': id, 'time': timestamp, 'title': 'Checks', 'view': table});
    final first = at('a', 1000);
    expect(first.recordedView, isNotNull);
    expect(first.recordedView!.view, table);
    expect(first.recordedView!.title, 'Checks');
    expect(first.sameAs(at('a', 1000)), isTrue);
    expect(first.sameAs(at('b', 1000)), isFalse);
    expect(first.sameAs(at('a', 2000)), isFalse);
    expect(
      DsBotItem.fromJson({'kind': 'closed', 'view': table})
          .sameAs(DsBotItem.fromJson({'kind': 'closed', 'view': table})),
      isFalse,
    );
  });

  test('stable room entry id survives pending-to-recorded transition', () {
    DsBotItem item(bool pending, String id) => DsBotItem.fromJson({
      'kind': pending ? 'view' : 'closed',
      'id': id,
      'callId': 'reused',
      'time': 1000,
      'view': table,
      if (pending) 'pending': true,
    });
    final pending = item(true, 'stable');
    final settled = item(false, 'stable');
    expect(pending.sameAs(settled), isTrue);
    expect(settled.sameAs(pending), isTrue);
    expect(item(true, 'distinct').sameAs(settled), isFalse);
  });

  test('without stable room ids, pending is never a historical record match', () {
    DsBotItem item(bool pending) => DsBotItem.fromJson({
      'kind': pending ? 'view' : 'closed',
      'callId': 'reused',
      'time': 1000,
      'view': table,
      if (pending) 'pending': true,
    });
    expect(item(true).sameAs(item(false)), isFalse);
    expect(item(false).sameAs(item(true)), isFalse);
    expect(item(false).sameAs(item(false)), isTrue);
  });
}
