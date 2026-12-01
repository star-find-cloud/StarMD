import 'package:flark_flutter/flark_flutter.dart';
import 'package:flutter/material.dart';

class FlarkProbePage extends StatefulWidget {
  const FlarkProbePage({super.key});

  @override
  State<FlarkProbePage> createState() => _FlarkProbePageState();
}

class _FlarkProbePageState extends State<FlarkProbePage> {
  late final FlarkController _table;
  FlarkController? _large;
  bool _showLarge = false;

  @override
  void initState() {
    super.initState();
    _table = FlarkController(
      markdown:
          '# 标题\r\n\r\n目标 📝 e\u0301  \r\n\n~~~\r\n[[unknown]]\r\n~~~\r\n\r\n'
          '| 领域 | 计划 |\r\n| :--- | ---: |\r\n| 编辑 |  待办  |\r\n\r\n尾行  ',
    );
  }

  void _selectSample(Set<bool> selection) {
    final large = selection.single;
    if (large && _large == null) {
      const row = '## Note\n\nRegular **bold** text and `code`.\n\n';
      const size = 100 * 1024;
      _large = FlarkController(
        markdown: (row * (size ~/ row.length + 1)).substring(0, size),
        syncLimit: 128 * 1024,
        liveLimits: const FlarkLiveLimits(
          lines: 12000,
          blocks: 12000,
          runs: 32768,
        ),
      );
    }
    setState(() => _showLarge = large);
  }

  @override
  void dispose() {
    _table.dispose();
    _large?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Flark')),
    body: SafeArea(
      child: Column(
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('GFM')),
              ButtonSegment(value: true, label: Text('100 KiB')),
            ],
            selected: {_showLarge},
            onSelectionChanged: _selectSample,
          ),
          Expanded(
            child: FlarkEditor(
              controller: _showLarge ? _large! : _table,
              autofocus: true,
            ),
          ),
        ],
      ),
    ),
  );
}
