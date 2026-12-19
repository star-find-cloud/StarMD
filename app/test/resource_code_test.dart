import 'package:flark/code.dart';
import 'package:flark_flutter/resource_code.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a later source page preserves HTML multiline comment state', () {
    final first = '<!--\n${'note\n' * 2100}';
    const rest = 'second page -->\n<html>';
    final tokens = highlightResourcePage('$first$rest', 'html', first.length);
    expect(
      codeSyntaxRole(
        tokens.firstWhere((token) => token.start == first.length).kind,
      ),
      CodeSyntaxRole.comment,
    );
  });

  test('a later source page preserves JavaScript template literal state', () {
    final first = 'const value = `\n${'line\n' * 2100}';
    const rest = 'second page`;\nconst done = true;';
    final tokens = highlightResourcePage(
      '$first$rest',
      'javascript',
      first.length,
    );
    expect(
      codeSyntaxRole(
        tokens.firstWhere((token) => token.start == first.length).kind,
      ),
      CodeSyntaxRole.string,
    );
    expect(
      tokens.any(
        (token) => codeSyntaxRole(token.kind) == CodeSyntaxRole.keyword,
      ),
      isTrue,
    );
  });
}
