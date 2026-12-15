import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/clarification_choices.dart';

void main() {
  test('an explicit prompt after a summary binds only to its own list', () {
    const summary = '内容要点：\n1. 外形\n2. 行为\n\n请选择：';
    final result = clarificationChoices('$summary\n\n1. 精简\n2. 详细');
    expect(result?.question, summary);
    expect(result?.options, ['精简', '详细']);
    expect(
      clarificationChoices('1. 正式\n2. 口语\n\n以上哪种更合适？\n\n- 两版均保留标题\n- 两版均不改结尾'),
      isNull,
    );
    expect(
      clarificationChoices('请选择：\n1. 甲\n2. 乙\n\n请选择：\n1. 丙\n2. 丁'),
      isNull,
    );
  });

  test('approval, save and permission actions stay in the original reply', () {
    for (final response in [
      '请选择：\n1. 确认保存这份提案，并继续补索引\n2. 继续讨论',
      '请选择：\n1. 继续讨论\n2. **先扩大授权**，把上级目录一并纳入',
      '请选择：\n1. 允许读取 doc/\n2. 我来补充正文',
      '请选择：\n1. 批准提案\n2. 驳回此修改',
      '请选择是否保存当前文档：\n1. 是\n2. 否',
      '是否保存当前文档？\n请选择：\n1. 是\n2. 否',
      '是否要保存当前文档？\n请选择：\n1. 是\n2. 否',
      '是否需要授权？\n请选择：\n1. 是\n2. 否',
      '请选择是否需要授权？\n1. 是\n2. 否',
      '是否保存当前文档？\n### 请选择：\n1. 是\n2. 否',
      '是否授权读取目录？\n\n**请选择：**\n\n1. 是\n2. 否',
      'Should I save the current document?\nPlease choose:\n1. Yes\n2. No',
      '请选择：\n1. 是，确认保存\n2. 否，继续讨论',
      '请选择：\n1. 同意，扩大授权\n2. 暂不处理',
      '1. 是\n2. 否\n\n请选择是否授权读取目录？',
      'Please choose whether to save this file:\n1. Yes\n2. No',
      'Choose one:\n1. Yes, approve\n2. Keep discussing',
      '你想应用到草稿，还是继续讨论？',
      'Should I save the document or keep editing?',
      'Choose one:\n1. Approve the proposal\n2. Edit it',
      'Please choose:\n1. Grant access\n2. Keep discussing',
      'Please choose:\n1. Apply the changes\n2. Reject',
    ]) {
      expect(clarificationChoices(response), isNull, reason: response);
    }
    expect(clarificationChoices('请选择：\n1. 解释保存位置的差异\n2. 先讨论授权流程')?.options, [
      '解释保存位置的差异',
      '先讨论授权流程',
    ]);
    expect(clarificationChoices('请选择：\n1. 保存方式说明\n2. 授权范围说明')?.options, [
      '保存方式说明',
      '授权范围说明',
    ]);
    for (final prompt in [
      '是否保留标题？\n请选择：\n1. 是\n2. 否',
      '是否继续讨论地图？\n请选择：\n1. 是\n2. 否',
      '是否改为第一人称？\n请选择：\n1. 是\n2. 否',
      '请选择：\n1. 写入范围说明\n2. 保存方式说明',
      'Please choose:\n1. Save space by shortening the intro\n2. Keep the intro',
    ]) {
      expect(
        clarificationChoices(prompt)?.options,
        hasLength(2),
        reason: prompt,
      );
    }
  });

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
