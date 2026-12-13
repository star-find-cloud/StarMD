import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/clarification_choices.dart';

void main() {
  test('extracts a list and preserves the surrounding Markdown', () {
    final result = clarificationChoices('''
两种方案都会保留现有文件。

**请问选择哪种方式？**

1. 在 `doc` 下创建并列目录 A 和 B
2. **在 doc 下创建嵌套目录 A/B**（推荐）
''');

    expect(result?.question, '两种方案都会保留现有文件。\n\n**请问选择哪种方式？**');
    expect(result?.options, ['在 doc 下创建并列目录 A 和 B', '在 doc 下创建嵌套目录 A/B（推荐）']);
    expect(() => result!.options.add('extra'), throwsUnsupportedError);
  });

  test('recognizes a question after an English unordered list', () {
    final result = clarificationChoices('''
I found two ways to organize the pages.

- Create sibling directories (recommended)
- Create a nested directory

Which option would you prefer?
''');

    expect(
      result?.question,
      'I found two ways to organize the pages.\n\nWhich option would you prefer?',
    );
    expect(result?.options, [
      'Create sibling directories (recommended)',
      'Create a nested directory',
    ]);
  });

  test('preserves both directory paths in an inline clarification', () {
    const prompt =
        '请确认：你想在 doc/设计文档 下新建两个并列目录（地图子类设计 和 敌怪子类设计），'
        '还是新建嵌套目录 doc/设计文档/地图子类设计/敌怪子类设计？';
    final result = clarificationChoices(prompt);

    expect(result?.question, isEmpty);
    expect(result?.options, [
      '在 doc/设计文档 下新建两个并列目录（地图子类设计 和 敌怪子类设计）',
      '新建嵌套目录 doc/设计文档/地图子类设计/敌怪子类设计',
    ]);
  });

  test('recognizes an English inline clarification', () {
    final result = clarificationChoices(
      'Would you rather move the folder, or keep it here?',
    );

    expect(result?.options, ['move the folder', 'keep it here']);
  });

  test('accepts five options and Chinese enumerators', () {
    final result = clarificationChoices(
      '请选择一种方式：\n1、使用 A\n2、使用 B\n3、使用 C\n4、使用 D\n5、使用 E',
    );

    expect(result?.options, ['使用 A', '使用 B', '使用 C', '使用 D', '使用 E']);
  });

  test('rejects explanations, illustrative blocks and unsuitable choices', () {
    final rejected = [
      '我已完成两个步骤：\n1. 创建目录\n2. 更新文档',
      'The notes explain which option was chosen.\n- A\n- B',
      'How does it work?\n1. Step one\n2. Step two',
      '请选择：\n1. A',
      '请选择：\n1. A\n2. B\n3. C\n4. D\n5. E\n6. F',
      '请选择：\n1. Alpha\n2. **alpha**',
      '请选择：\n1. A\n2. B\u200B',
      '请选择：\n1. A\n2. B\u202E',
      '请选择：\n1. A\n2. [B](https://example.com)',
      '请选择：\n1. A\n2. <!-- B -->',
      '请选择：\n1. A\n2. B${List.filled(180, 'x').join()}',
      '> 请选择：\n> 1. A\n> 2. B',
      '> 请选择：\n1. A\n2. B',
      '```text\n请选择：\n1. A\n2. B\n```',
      '    请选择：\n    1. A\n    2. B',
      'Should I choose A or B or C?',
    ];

    for (final response in rejected) {
      expect(clarificationChoices(response), isNull, reason: response);
    }
  });
}
