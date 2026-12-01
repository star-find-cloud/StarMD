import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd_merge_probe/src/strings.dart';

void main() {
  testWidgets('progress formats zero, one and multiple unresolved conflicts', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    const strings = MergeStrings('en');
    expect(
      strings.progress(context, 0, 0, 0),
      'Conflict 0 / 0 · 0 unresolved conflicts',
    );
    expect(
      strings.progress(context, 1, 2, 1),
      'Conflict 1 / 2 · 1 unresolved conflict',
    );
    expect(
      strings.progress(context, 1, 2, 2),
      'Conflict 1 / 2 · 2 unresolved conflicts',
    );
    expect(
      const MergeStrings('zh').progress(context, 1, 2, 2),
      '冲突 1 / 2 · 待解决 2',
    );
  });
}
