import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flark_flutter/flark_flutter.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as host;
import 'package:flutter/foundation.dart' show debugPrint, kProfileMode;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livemd_flutter/livemd_flutter.dart';
import 'package:starmd_editor_probe/editor_probe.dart';

double? p95Milliseconds(List<int> samples) {
  if (samples.isEmpty) return null;
  final sorted = [...samples]..sort();
  return sorted[(sorted.length * .95).ceil() - 1] / 1000;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const dense = '## Note\n\nRegular **bold** text and `code`.\n\n';
  const prose =
      '## 开发笔记\n\n'
      '这个文档记录本地编辑器的行为和验收方法。用户在手机上保存原文后，可以在桌面查看同一份记录。'
      '修改一段内容时，其他段落的换行、空格和标记都应保留。编辑期间从源码模式切回原位模式时，'
      '**文档历史**仍保留此前的操作。提交之前可以用 `git diff` 对照修改内容。\n\n'
      '- [ ] 在两个设备上检查变更\n\n';
  for (final editor in ['livemd', 'flark']) {
    for (final (sizeKiB, kind, row) in [
      (10, 'dense', dense),
      (100, 'dense', dense),
      (100, 'prose', prose),
    ]) {
      testWidgets('profile $editor $sizeKiB KiB $kind', (tester) async {
        expect(Platform.isAndroid, isTrue);
        expect(kProfileMode, isTrue, reason: 'Run this suite with --profile.');
        final bytes = sizeKiB * 1024;
        final rowBytes = utf8.encode(row).length;
        final tail = kind == 'dense'
            ? row.substring(0, bytes % rowBytes)
            : 'a' * (bytes % rowBytes);
        final source = row * (bytes ~/ rowBytes) + tail;
        expect(utf8.encode(source).length, bytes);
        final heading = kind == 'dense' ? 'Note' : '开发笔记';
        const start = 3;
        expect(source.indexOf(heading), start);

        final keyboard = tester.testTextInput..register();
        LiveMarkdownController? live;
        FlarkController? flark;
        host.FlarkController? bridge;
        FlarkPaintObservation? paint;
        final timings = <FrameTiming>[];
        void collect(List<FrameTiming> values) => timings.addAll(values);
        binding.addTimingsCallback(collect);
        final rssBefore = ProcessInfo.currentRss;
        var maxObservedRss = rssBefore;
        try {
          if (editor == 'livemd') {
            live = LiveMarkdownController(text: source);
            await tester.pumpWidget(
              MaterialApp(home: EditorProbePage(controller: live)),
            );
            await tester.showKeyboard(find.byType(EditableText));
            live.setSelection(const TextSelection.collapsed(offset: start));
          } else {
            flark = FlarkController(
              markdown: source,
              syncLimit: 128 * 1024,
              liveLimits: const FlarkLiveLimits(
                lines: 12000,
                blocks: 12000,
                runs: 32768,
              ),
            );
            await flark.ready;
            bridge = host.FlarkController(flark.session.engine!);
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: host.FlarkEditorWidget(
                    controller: bridge,
                    session: flark.session,
                    autofocus: true,
                    onPaint: (value) => paint = value,
                  ),
                ),
              ),
            );
            flark.setSelection(start, start);
          }
          await tester.pump();
          expect(keyboard.hasAnyClients, isTrue);
          var local = TextEditingValue.fromJSON(keyboard.editingState!);
          final samples = <int>[];
          for (var step = 0; step < 21; step++) {
            final caret = local.selection.extentOffset;
            final update = TextEditingValue(
              text: local.text.replaceRange(caret, caret, 'x'),
              selection: TextSelection.collapsed(offset: caret + 1),
            );
            final previousState = keyboard.editingState;
            final stopwatch = Stopwatch()..start();
            keyboard.updateEditingValue(update);
            await tester.pump();
            stopwatch.stop();
            if (step > 0) samples.add(stopwatch.elapsedMicroseconds);
            final typed = 'x' * (step + 1);
            final expected = source.replaceRange(start, start, typed);
            if (live != null) {
              expect(live.text == expected, isTrue);
              final rendered = tester.allRenderObjects
                  .whereType<RenderEditable>()
                  .single;
              expect(rendered.plainText.contains('$typed$heading'), isTrue);
            } else {
              expect(flark!.markdown == expected, isTrue);
              expect(flark.state.mode, FlarkMode.rendered);
              expect(
                paint!.rows.any((line) => line.contains('$typed$heading')),
                isTrue,
              );
            }
            final rss = ProcessInfo.currentRss;
            if (rss > maxObservedRss) maxObservedRss = rss;
            local = identical(previousState, keyboard.editingState)
                ? update
                : TextEditingValue.fromJSON(keyboard.editingState!);
          }
          // Timing callbacks arrive in batches. This delay is outside samples.
          await Future<void>.delayed(const Duration(seconds: 1));
          final report = <String, Object?>{
            'editor': editor,
            'mode': 'profile',
            'sizeKiB': sizeKiB,
            'fixture': kind,
            'samples': samples.length,
            'inputToPumpP95Ms': p95Milliseconds(samples),
            // Whole case frames include initial layout and caret animation.
            'caseFrameCount': timings.length,
            'caseBuildP95Ms': p95Milliseconds([
              for (final timing in timings) timing.buildDuration.inMicroseconds,
            ]),
            'caseRasterP95Ms': p95Milliseconds([
              for (final timing in timings)
                timing.rasterDuration.inMicroseconds,
            ]),
            'rssBeforeBytes': rssBefore,
            'rssAfterBytes': ProcessInfo.currentRss,
            'maxObservedRssBytes': maxObservedRss,
          };
          // Synthetic benchmark measurements only, no document/input content.
          debugPrint('STARMD_EDITOR_PROFILE ${jsonEncode(report)}');
          binding.reportData ??= <String, dynamic>{};
          binding.reportData!['${editor}_${sizeKiB}_$kind'] = report;
        } finally {
          binding.removeTimingsCallback(collect);
          await tester.pumpWidget(const SizedBox());
          bridge?.dispose();
          flark?.dispose();
          live?.dispose();
          keyboard.unregister();
        }
      }, timeout: const Timeout(Duration(minutes: 10)));
    }
  }
}
