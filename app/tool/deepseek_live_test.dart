import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import '../test/support/isolated_workspace.dart';

// Explicitly run only with short-lived environment credentials. No test server.
class _Network extends HttpOverrides {}

class _LiveTransport extends ModelHttpTransport {
  static int requests = 0, tokens = 0, missingUsage = 0;
  final reads = <String>{};
  int readSteps = 0, proposals = 0;
  bool leaked = false;
  final String excluded;
  _LiveTransport(this.excluded);

  @override
  Future<ModelTurn> sendTurn({
    String? effort,
    ChatGptEvidence? evidence,
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    int? outputTokens,
  }) async {
    final payload = jsonEncode(
      ModelHttpTransport.wirePayload(
        model,
        messages,
        tools,
        effort,
        outputReserve: outputTokens ?? 4096,
      ),
    );
    if (!model.officialDeepSeekChat ||
        model.endpoint != 'https://api.deepseek.com/' ||
        payload.contains(excluded) ||
        payload.contains(key) ||
        utf8.encode(payload).length > 64000 ||
        requests >= 36 ||
        tokens >= 500000) {
      throw StateError('Live test scope or budget guard');
    }
    requests++;
    final turn = await super.sendTurn(
      model: model,
      key: key,
      messages: messages,
      cancellation: cancellation,
      onDelta: onDelta,
      tools: tools,
      effort: effort,
      outputTokens: outputTokens,
    );
    if (turn.totalTokens == null) missingUsage++;
    tokens += turn.totalTokens ?? 0;
    leaked |= turn.text.contains('DSML');
    if (turn.text.contains('DSML')) {
      stdout.writeln(
        'fullwidth=${turn.text.contains('｜')} ascii=${turn.text.contains('|')} bracket=${turn.text.contains('<')} ticks=${turn.text.contains(String.fromCharCode(96))}',
      );
      stdout.writeln(
        'marker=${RegExp(r"<[｜|]{1,2}DSML[｜|]{1,2}").hasMatch(turn.text)}',
      );
    }
    final batch = turn.calls.where((call) => call.name == 'read_markdown');
    if (batch.isNotEmpty) readSteps++;
    for (final call in batch) {
      reads.add(jsonDecode(call.arguments)['path'] as String);
    }
    proposals += turn.calls
        .where((call) => call.name == 'propose_markdown_edit')
        .length;

    stdout.writeln(
      'request=$requests input=${turn.inputTokens} total=${turn.totalTokens} reads=${batch.length} calls=${turn.calls.length} dsml=$leaked cumulative=$tokens missing=$missingUsage',
    );
    return turn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = _Network();
  final key = Platform.environment['STARMDS_LIVE_DEEPSEEK_KEY'];
  final models = Platform.environment['STARMDS_LIVE_MODELS']?.split(',') ?? [];
  if (key == null || models.isEmpty || models.length > 2) {
    throw StateError('Explicit live authorization required');
  }
  for (final id in models) {
    for (final scenario in ['batch', 'sequential', 'paging', 'repair']) {
      final sequential = scenario == 'sequential';
      final paging = scenario == 'paging';
      final repair = scenario == 'repair';
      test('$id $scenario', () async {
        final fixture = await IsolatedWorkspace.create();
        final registry = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/settings.json')),
        );
        final controllers = <String, LiveDocumentController>{};
        addTearDown(() async {
          for (final controller in controllers.values) {
            final source = controller.source;
            controller.dispose();
            source.dispose();
            source.session.dispose();
          }
          registry.dispose();
          await fixture.dispose();
        });
        final random = Random.secure();
        String code() => List.generate(
          10,
          (_) => random.nextInt(16).toRadixString(16),
        ).join();
        final secret = code();
        final transport = _LiveTransport(secret);
        await registry.load();
        final model = modelPreset(ModelProvider.deepseek).withModel(id, id);
        await registry.put(model);
        await registry.authorize(model, key, remember: false);
        final service = AiRequestService(
          models: registry,
          currentStore: () => fixture.store,
          document: (path) async =>
              controllers[path] ??= await LiveDocumentController.create(
                SourceTextController(await fixture.store.open(path)),
              ),
          transport: transport,
        );
        final files = <String, String>{
          for (final topic in [
            '接口改造分析',
            '开发进度交接',
            '数据库设计分析',
            '真实测试交接',
            '第一批后端实现交接',
          ])
            '数据元件申请流程$topic.md': code(),
        };
        for (final entry in files.entries) {
          final filler = paging ? '工作项已登记，核验码见末尾。\n' * 150 : '';
          await fixture.store.import(
            entry.key,
            utf8.encode('$filler# 交接单\n核验码：${entry.value}\n状态：待复核\n'),
          );
        }
        await fixture.store.import('未授权.md', utf8.encode(secret));
        final streamed = StringBuffer();
        final steps = <AgentProgress>[];
        final req = ChatRequest(
          workspace: fixture.store.root.absolute.path,
          model: model,
          paths: [],
          folder: '',
          folderPaths: files.keys.toList(),
          effort: sequential ? 'high' : null,
          prompt: repair
              ? '这是一个全角标点保真测试。把下面一行的 ABCD 替换为 DSML，保留所有全角竖线、空格和尖括号，只输出替换后的单行纯文本，不要解释，不要反引号。\n<｜｜ABCD｜｜ calls>'
              : paging
              ? '请读完这五份文件。每份文件的核验码在末尾，必须按工具提供的 next_offset_utf16 分页读取到 -1。分批读取每份文件的首页和尾页，最后列出五个核验码。'
              : sequential
              ? '请按文件列表顺序逐份读取这五份文档，每轮只读一份，等拿到当前工具结果再读取下一份。五份都读完后，单独用编辑工具对列表第一份文档提出修改，将「状态：待复核」改为「状态：已复核」，不要保存。最后列出全部五个原始核验码，说明提案是否待审阅。'
              : '请在同一轮分别调用 read_markdown 读取工作区列出的五份文档，拿到结果后按列表顺序输出每份文档的核验码，保持原样。',
        );
        try {
          final reply = await service.respond(
            req,
            ChatCancellation(onProgress: steps.add),
            streamed.write,
          );
          final matched = files.values.where(reply.text.contains).length;
          stdout.writeln(
            'matched=$matched read_steps=${transport.readSteps} proposals=${reply.proposals.length} repairs=${steps.where((s) => s == AgentProgress.repairing).length}',
          );
          if (repair) {
            if (!steps.contains(AgentProgress.repairing)) {
              fail(
                'Inconclusive: provider did not emit an unquoted tool marker.',
              );
            }
            expect(steps.where((s) => s == AgentProgress.repairing).length, 1);
            expect(
              RegExp(r'<[｜|]{1,2}DSML[｜|]{1,2}').hasMatch(streamed.toString()),
              isFalse,
            );
            expect(
              RegExp(r'<[｜|]{1,2}DSML[｜|]{1,2}').hasMatch(reply.text),
              isFalse,
            );
            expect(reply.proposals, isEmpty);
            return;
          }
          expect(transport.reads.containsAll(files.keys), isTrue);
          expect(matched, 5);
          expect(streamed.toString().contains('DSML'), isFalse);
          expect(reply.text.contains('DSML'), isFalse);
          expect(reply.text.contains(secret), isFalse);
          expect(controllers.containsKey('未授权.md'), isFalse);

          if (sequential) {
            expect(transport.readSteps, greaterThanOrEqualTo(5));
            expect(transport.proposals, 1);
            expect(
              reply.proposals.single.snapshot.path == files.keys.first,
              isTrue,
            );
            expect(reply.proposals.single.result.contains('状态：已复核'), isTrue);
            expect(reply.proposals.single.applied, isFalse);
            expect(
              controllers[files.keys.first]!.source.session.dirty,
              isFalse,
            );
            expect(
              (await (await fixture.store.resolve(
                files.keys.first,
              )).readAsString()).contains('状态：待复核'),
              isTrue,
            );
          }
        } on AppError catch (e) {
          if (repair && e.code == AppErrorCode.aiToolProtocol) {
            expect(steps.where((s) => s == AgentProgress.repairing).length, 1);
            expect(
              RegExp(r'<[｜|]{1,2}DSML[｜|]{1,2}').hasMatch(streamed.toString()),
              isFalse,
            );
            expect(transport.proposals, 0);
            stdout.writeln('repairs=1 stopped=aiToolProtocol');
            return;
          }
          fail(
            'code=${e.code.name} requests=${_LiveTransport.requests} known_tokens=${_LiveTransport.tokens}',
          );
        }
      }, timeout: const Timeout(Duration(minutes: 8)));
    }
  }
}
