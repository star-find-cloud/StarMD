import 'package:flutter/material.dart';

import '../ai/chat_session.dart';
import '../ai/token_usage.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

Strings _strings(BuildContext context) =>
    Strings(Localizations.localeOf(context).languageCode == 'zh');

String _line(BuildContext context, UsageTotals totals) {
  final number = MaterialLocalizations.of(context).formatDecimal;
  return _strings(context).usageLine(
    totals.total == null ? null : number(totals.total!),
    totals.unknown > 0,
    totals.requests,
    totals.tools,
    number,
  );
}

String _model(ChatTurn turn) =>
    {?turn.displayModelName, ?turn.displayModelApiId}.join(' · ');

/// Shows recorded usage for this attempt. The conversation owns the records.
class TurnUsageButton extends StatelessWidget {
  const TurnUsageButton({super.key, required this.turn, required this.session});
  final ChatTurn turn;
  final ChatSession session;

  @override
  Widget build(BuildContext context) {
    final items = turn.usage;
    final totals = UsageTotals(items);
    return Tooltip(
      message: _strings(context).get('usageDetails'),
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: context.secondaryText,
          textStyle: Theme.of(context).textTheme.bodySmall,
          visualDensity: VisualDensity.compact,
        ),
        onPressed: () {
          final cumulative = UsageTotals(session.turns.expand((t) => t.usage));
          showPanelDialog<void>(
            context: context,
            builder: (context) {
              final s = _strings(context);
              final local = MaterialLocalizations.of(context);
              return _UsageDialog(
                title: s.get('usageDetails'),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: items.length + 2,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return _Figures(
                        totals,
                        title: [
                          if (_model(turn).isNotEmpty) _model(turn),
                          if (turn.attempt > 1)
                            s.usageRetry(local.formatDecimal(turn.attempt - 1)),
                        ].join(' · '),
                      );
                    }
                    if (index == 1) {
                      return _Figures(cumulative, title: s.get('usageSession'));
                    }
                    final item = items[index - 2];
                    final at = item.at.toLocal();
                    return _Figures(
                      UsageTotals([item]),
                      title: s.usageRequest(
                        local.formatDecimal(index - 1),
                        local.formatCompactDate(at),
                        TimeOfDay.fromDateTime(at).format(context),
                      ),
                    );
                  },
                ),
              );
            },
          );
        },
        child: Text(_line(context, totals)),
      ),
    );
  }
}

class _UsageDialog extends StatelessWidget {
  const _UsageDialog({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
            Flexible(child: child),
          ],
        ),
      ),
    ),
  );
}

class _Figures extends StatelessWidget {
  const _Figures(this.totals, {this.title});
  final UsageTotals totals;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final number = MaterialLocalizations.of(context).formatDecimal;
    final s = _strings(context);
    Widget metric(String key, int? value, [int missing = 0]) => Text(
      s.usageMetric(key, value == null ? null : number(value), missing > 0),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: PrototypePanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            if (title != null)
              Text(title!, style: Theme.of(context).textTheme.titleSmall),
            Text(
              _line(context, totals),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            DefaultTextStyle(
              style: Theme.of(context).textTheme.bodySmall!
                  .copyWith(color: context.secondaryText),
              child: Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  metric('usageInput', totals.input, totals.missingInput),
                  metric('usageCached', totals.cached, totals.missingCache),
                  metric('usageOutput', totals.output, totals.missingOutput),
                  metric(
                    'usageReasoning',
                    totals.reasoning,
                    totals.missingReasoning,
                  ),
                  metric('usageBytes', totals.bytes),
                  metric('usageReads', totals.reads),
                  metric('usageRepeated', totals.repeatedReads),
                  if (totals.unknown > 0)
                    metric('usageUnknown', totals.unknown),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens a read-only snapshot of requests retained in the supplied sessions.
Future<void> showTokenUsage(BuildContext context, List<ChatSession> sessions) {
  final rows =
      <
        ({DateTime date, String? model, ChatSession session, TokenUsage item})
      >[];
  final models = <String, String>{};
  final chats = <ChatSession, String>{};
  final s = _strings(context);
  for (final chat in sessions) {
    for (final turn in chat.turns) {
      final usage = turn.usage;
      if (usage.isEmpty) continue;
      final key = turn.usageModelKey;
      if (key != null) models[key] = _model(turn);
      chats[chat] = chat.title.isEmpty ? s.get('chatNew') : chat.title;
      for (final item in usage) {
        rows.add((
          date: DateUtils.dateOnly(item.at.toLocal()),
          model: key,
          session: chat,
          item: item,
        ));
      }
    }
  }
  final dates = rows.map((row) => row.date).toSet().toList()
    ..sort((a, b) => b.compareTo(a));
  DateTime? date;
  String? model;
  ChatSession? chat;
  return showPanelDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final totals = UsageTotals(
          rows
              .where(
                (row) =>
                    (date == null || date == row.date) &&
                    (model == null || model == row.model) &&
                    (chat == null || chat == row.session),
              )
              .map((row) => row.item),
        );
        return _UsageDialog(
          title: s.get('usageSummary'),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Text(
                  s.get('usageScope'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (rows.isNotEmpty) ...[
                  _filter('usage-date', s.get('usageDates'), date, {
                    for (final day in dates)
                      day: MaterialLocalizations.of(context)
                          .formatCompactDate(day),
                  }, (value) => update(() => date = value)),
                  _filter(
                    'usage-model',
                    s.get('usageModels'),
                    model,
                    models,
                    (value) => update(() => model = value),
                  ),
                  _filter(
                    'usage-session',
                    s.get('usageSessions'),
                    chat,
                    chats,
                    (value) => update(() => chat = value),
                  ),
                ],
                if (totals.requests == 0)
                  Text(s.get('usageEmpty'))
                else ...[
                  _Figures(totals),
                  Text(
                    s.get('usagePricing'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (model == null)
                    Text(s.get('usageSelectModel'))
                  else if (totals.unknown +
                          totals.missingInput +
                          totals.missingOutput >
                      0)
                    Text(s.get('usageIncomplete'))
                  else
                    _Pricing(key: ValueKey(model), totals: totals),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}

Widget _filter<T extends Object>(
  String key,
  String all,
  T? value,
  Map<T, String> labels,
  ValueChanged<T?> change,
) {
  final occurrences = <String, int>{};
  String distinguish(String label) {
    final n = occurrences.update(label, (n) => n + 1, ifAbsent: () => 1);
    return n == 1 ? label : '$label ($n)';
  }

  return DropdownButton<T>(
    key: ValueKey(key),
    isExpanded: true,
    value: value,
    items: [
      DropdownMenuItem(child: Text(all)),
      for (final entry in labels.entries)
        DropdownMenuItem(
          value: entry.key,
          child: Text(
            distinguish(entry.value),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ],
    onChanged: change,
  );
}

class _Pricing extends StatefulWidget {
  const _Pricing({super.key, required this.totals});
  final UsageTotals totals;

  @override
  State<_Pricing> createState() => _PricingState();
}

class _PricingState extends State<_Pricing> {
  final rates = <String, double?>{};

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    Widget rate(String key, String label) => TextField(
      key: ValueKey('usage-$key-rate'),
      decoration: InputDecoration(
        labelText: s.get(label),
        errorText: rates.containsKey(key) && rates[key] == null
            ? s.get('usageInvalidRate')
            : null,
      ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onChanged: (text) => setState(() {
        final n = double.tryParse(text);
        if (text.isEmpty) {
          rates.remove(key);
        } else {
          rates[key] = n != null && n.isFinite && n >= 0 ? n : null;
        }
      }),
    );
    final price = switch ((rates['input'], rates['cached'], rates['output'])) {
      (final input?, final cached?, final output?) => widget.totals.estimate(
        inputRate: input,
        cachedRate: cached,
        outputRate: output,
      ),
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(s.get('usageRates')),
        if (widget.totals.missingCache > 0) Text(s.get('usageCacheMissing')),
        rate('input', 'usageInput'),
        rate('cached', 'usageCached'),
        rate('output', 'usageOutput'),
        if (price != null)
          Text(
            s.usageCost(
              price > 0 && price < 0.000001
                  ? '< 0.000001'
                  : price.toStringAsFixed(6),
            ),
            key: const ValueKey('usage-estimate'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
      ],
    );
  }
}
