import 'package:flutter_test/flutter_test.dart';
import 'package:olivos_companion/data/local_operation_cancellation.dart';

void main() {
  test('取消令牌支持幂等取消、监听回调与 throwIfCancelled', () async {
    final cancellation = LocalOperationCancellation();
    var calls = 0;
    var whenCancelledCompleted = false;
    cancellation.whenCancelled.then((_) => whenCancelledCompleted = true);
    cancellation.addListener(() => calls++);

    expect(cancellation.isCancelled, isFalse);
    cancellation.throwIfCancelled();

    cancellation.cancel();
    cancellation.cancel();

    expect(cancellation.isCancelled, isTrue);
    expect(calls, 1);
    await Future<void>.delayed(Duration.zero);
    expect(whenCancelledCompleted, isTrue);
    expect(
      cancellation.throwIfCancelled,
      throwsA(isA<LocalInstanceCancelledException>()),
    );
  });

  test('取消后新增监听立即触发', () {
    final cancellation = LocalOperationCancellation()..cancel();
    var called = false;
    cancellation.addListener(() => called = true);
    expect(called, isTrue);
  });
}
