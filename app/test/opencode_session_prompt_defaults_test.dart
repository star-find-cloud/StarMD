import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_prompt_defaults.dart';

void main() {
  test(
    'unmeasured text includes prompt and tool payload, not native metadata',
    () {
      const estimateMessages = [
        SessionModelMessage(
          role: 'system',
          content: [
            {'type': 'text', 'text': '12345678'},
          ],
        ),
        SessionModelMessage(
          role: 'assistant',
          content: [
            {
              'type': 'tool-call',
              'name': 'echo',
              'input': {'x': 0},
              'native': {
                'openai': {'signature': 'This is not token-counted.'},
              },
            },
          ],
        ),
        SessionModelMessage(
          role: 'tool',
          content: [
            {
              'type': 'tool-result',
              'content': [
                {'type': 'text', 'text': 'abcdefgh'},
                {'type': 'text', 'text': '1234'},
              ],
            },
          ],
        ),
      ];
      const tools = [
        SessionModelTool(name: 'echo', description: 'echo', parameters: {}),
      ];
      expect(estimateOpenCodeTextRequest(estimateMessages, tools), (
        measured: 0,
        estimated: 11,
      ));
    },
  );

  test(
    'the default prompt preserves ordinary dialogue and conditional tools',
    () {
      final noTools = openCodeSystemPrompt([]);
      expect(noTools, contains('Keep responses clear and concise'));
      expect(noTools, contains('Run independent tool calls in parallel'));
      expect(noTools, isNot(contains('Use the write tool')));
      expect(noTools, isNot(contains('Use the edit tool')));
      final edit = openCodeSystemPrompt(['edit', 'shell']);
      expect(edit, contains('`oldString` with `newString`'));
      expect(edit, isNot(contains('Use the write tool')));
      expect(edit, isNot(contains('shell')));
      final write = openCodeSystemPrompt(['write']);
      expect(write, contains('Use the write tool to create files'));
      expect(write, isNot(contains('Use the edit tool for targeted changes')));
    },
  );

  test(
    'primary reservation follows catalog fallback, max and context headroom',
    () {
      expect(
        openCodePrimaryOutputLimit(catalogOutput: 0, contextWindow: 0),
        32000,
      );
      expect(
        openCodePrimaryOutputLimit(catalogOutput: 500000, contextWindow: 0),
        256000,
      );
      expect(
        openCodePrimaryOutputLimit(catalogOutput: 16000, contextWindow: 8192),
        16000,
      );
      expect(
        openCodePrimaryOutputLimit(
          catalogOutput: 0,
          contextWindow: 10000,
          inputTokens: (measured: 2000, estimated: 4000),
        ),
        3300,
      );
      expect(
        openCodePrimaryOutputLimit(
          catalogOutput: 32000,
          contextWindow: 5000,
          inputTokens: (measured: 5000, estimated: 5),
        ),
        1024,
      );
      expect(
        openCodePrimaryOutputLimit(
          catalogOutput: 512,
          contextWindow: 5000,
          inputTokens: (measured: 5000, estimated: 5),
        ),
        512,
      );
    },
  );
}
