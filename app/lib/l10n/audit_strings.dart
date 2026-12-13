import '../ai/reference_audit.dart';
import 'strings.dart';

String auditMenuLabel(Strings s) => s.auditSemantic;

String localAuditMenuLabel(Strings s) => s.auditLocalMenu;

extension AuditStrings on Strings {
  String get auditSemantic => zh ? '语义核查' : 'Semantic check';
  String get auditLocal => zh ? '本地交叉引用检查' : 'Local cross-reference check';
  String get auditLocalMenu => zh
      ? '本地交叉引用检查 · 0 次模型请求'
      : 'Local cross-reference check · 0 model requests';
  String get auditChooseOne => zh
      ? '请选一份文档进行核查。可以附加全文或指定选区。'
      : 'Choose one document to check. Attach the full document or a selection.';
  String get auditStart => zh ? '开始核查' : 'Start check';
  String auditWhole(String path) => zh ? '$path · 全文' : '$path · Full document';
  String auditSelection(String path, String range) =>
      zh ? '$path · 仅选区 $range' : '$path · Selection only $range';
  String auditModel(String name, String id) =>
      zh ? '模型 $name（$id）' : 'Model $name ($id)';
  String get auditLocalCost =>
      zh ? '本地检查 · 0 次模型请求' : 'Local check · 0 model requests';
  String get auditSession => zh
      ? '进度仅保留在当前会话中，重启后需重新发起。'
      : 'Progress is kept in this session. Start a new check after restarting.';
  String get auditSemanticSession => zh
      ? '已核查的语义进度会按文档指纹保存断点，文档未改动时重启后可自动续跑。'
      : 'Verified semantic progress is saved by document fingerprint and resumes after restart while the document is unchanged.';
  String get auditAutoContinueOption => zh
      ? '自动连续完成全部段落（在当前预算上限内自动推进，可随时停止）'
      : 'Automatically continue through remaining sections (within the budget limit; stop anytime)';
  String get auditAutoContinueCost => zh
      ? '开启自动连续模式时，本次核查会在预算上限内连续发送多段请求。'
      : 'With auto-continue enabled, this check may send multiple section requests within the budget limit.';
  String auditCost(bool subscription) => subscription
      ? (zh
            ? '本段最多发出 1 次模型请求，可能消耗订阅额度。'
            : 'This section sends up to one model request and may use your subscription allowance.')
      : (zh
            ? '本段最多发出 1 次模型请求，服务商可能计费。'
            : 'This section sends up to one model request and the provider may charge for it.');
  String auditRequests(String used, String max, String remaining) => zh
      ? '模型请求 $used/$max · 剩余请求额度 $remaining'
      : 'Model requests $used/$max · $remaining requests left';
  String auditTokens(String input, String output, String unknown) => zh
      ? '服务商已报告用量：输入 $input、输出 $output token。未返回完整用量的请求：$unknown。'
      : 'Provider-reported usage: $input input and $output output tokens. Requests without full usage: $unknown.';
  String auditTokenBudget(
    String input,
    String output,
    String maxInput,
    String maxOutput,
  ) => zh
      ? '预算已占用（含未返回用量的预留）：输入 $input/$maxInput、输出 $output/$maxOutput token。'
      : 'Budget used (including reservations for unreported usage): $input/$maxInput input and $output/$maxOutput output tokens.';
  String get auditInvalid => zh
      ? '进度已失效，文档或授权已变化。请核对范围后重新核查。'
      : 'Progress is no longer valid because the document or authorization changed. Review the scope and start again.';
  String get auditReading => zh ? '正在读取本段…' : 'Reading this section…';
  String get auditSummarizing =>
      zh ? '正在汇总已核查内容…' : 'Summarizing the checked content…';
  String get auditIncomplete => zh ? '核查未完成' : 'Check incomplete';
  String get auditComplete => zh ? '核查完成' : 'Check complete';
  String get auditReadWithReport => zh
      ? '全文已读，汇总可查看。请对照原文核对结论。'
      : 'Reading finished. Summary available. Verify conclusions against the source.';
  String get auditReadPending => zh
      ? '全文已读，汇总可查看。结论仍待核实。'
      : 'Reading finished. Summary available. Conclusions still need verification.';
  String get auditEvidence => zh ? '各段观察与依据' : 'Evidence across sections';
  String get auditSummaryIncomplete =>
      zh ? '已读完，汇总未完成。' : 'Reading finished. The summary is incomplete.';
  String get auditStopped => zh
      ? '已停止，已保留本次会话的核查进度。'
      : 'Stopped. Check progress is saved in this session.';
  String get auditFailed => zh
      ? '本段失败，已保留此前核实的范围。'
      : 'This section failed. Previously verified coverage is retained.';
  String get auditLimit => zh
      ? '已达本次核查上限。请改查指定章节，或另开一次核查。'
      : 'This check reached its limit. Check a specific section or start a new check.';
  String get auditStalled => zh
      ? '本段无法确认新的覆盖范围。请指定较小范围后重新核查。'
      : 'No new coverage could be verified. Select a smaller scope and start again.';
  String get auditContinue => zh ? '继续下一段' : 'Continue to the next section';
  String get auditContinuePaid => zh
      ? '继续下一段 · 可能产生费用'
      : 'Continue to the next section · Charges may apply';
  String get auditAutoContinuePaid => zh
      ? '自动连续完成剩余段 · 可能产生费用'
      : 'Auto-continue remaining sections · Charges may apply';
  String get auditRetryPaidSection =>
      zh ? '重试本段 · 可能产生费用' : 'Retry this section · Charges may apply';
  String get auditRetrySummary => zh ? '重试汇总' : 'Retry summary';
  String get auditRetryPaidSummary =>
      zh ? '重试汇总 · 可能产生费用' : 'Retry summary · Charges may apply';
  String get auditViewScope => zh ? '查看范围' : 'View scope';
  String get auditNoCoverage => zh
      ? '尚无可靠进度，下次将从头开始。'
      : 'No verified progress yet. The next attempt starts from the beginning.';
  String get auditSelectedOffsets => zh
      ? '区间为相对选区起点的 UTF-16 偏移。'
      : 'UTF-16 offsets are relative to the start of the selection.';
  String get auditDocumentOffsets => zh
      ? '区间为相对文档起点的 UTF-16 偏移。'
      : 'UTF-16 offsets are relative to the start of the document.';
  String auditRange(String start, String end) => '[$start, $end)';
  String auditCoverage(String covered, String total) => zh
      ? '已读 $covered/$total 个 UTF-16 单元'
      : 'Read $covered/$total UTF-16 units';
  String auditRead(String range) => zh ? '已读 $range' : 'Read $range';
  String auditUnread(String range) => zh ? '未读 $range' : 'Unread $range';
  String auditNext(String offset) =>
      zh ? '下次从偏移 $offset 开始。' : 'Next start offset: $offset.';
  String auditCurrent(String range) =>
      zh ? '本段范围 $range' : 'Current section $range';
  String auditCurrentStart(String offset) =>
      zh ? '本段起点为偏移 $offset。' : 'This section starts at offset $offset.';
  String auditPending(String count) =>
      zh ? '待核实 $count 项' : 'Pending items: $count';
  String auditQuestions(String count, {required bool earlier}) => earlier
      ? (zh ? '前段遗留待核（$count）' : 'Earlier questions still open ($count)')
      : (zh ? '本段新增待核（$count）' : 'New questions ($count)');
  String auditOrigin(String? range) => range == null
      ? (zh ? '历史记录，未记录提出范围' : 'Earlier record, range unavailable')
      : (zh ? '提出范围 $range' : 'Raised in $range');
  String auditRecheck(bool reply) => reply
      ? (zh ? '本轮有回应，尚未核实' : 'Response received, still unverified')
      : (zh ? '本轮未返回复核结果' : 'This round returned no verification result');
  String auditEarlierQuote(bool allRead) => allRead
      ? (zh
            ? '全文现已读完。以下为当时的原话，进度以当前已读范围为准。'
            : 'Full text has since been read. The earlier wording below reflects progress at that time.')
      : (zh
            ? '以下为前段原话，进度以当前已读范围为准。'
            : 'Earlier wording follows. See current coverage for progress.');
  String get auditReport => zh ? '查看报告' : 'View report';
  String get auditNoFindings => zh
      ? '在支持的语法中未找到交叉引用。'
      : 'No cross-references found in the supported syntax.';
  String get auditPreviousPage => zh ? '上一页' : 'Previous page';
  String get auditNextPage => zh ? '下一页' : 'Next page';
  String auditPage(String page, String total) =>
      zh ? '第 $page / $total 页' : 'Page $page of $total';
  String get auditLocalSyntax => zh
      ? '范围包括行内片段链接、带显式标签的引用链接、标题锚点、a 标签的 id/name 和 REF/ID。复杂跨行或嵌套语法、简写 [help]、其他 HTML 标签的 id 不在检查范围。外部网址和跨文件目标未核实。'
      : 'Covers inline fragment links, explicitly labeled reference links, heading anchors, id/name on a tags, and REF/ID markers. Complex multiline or nested forms, shortcut [help] references, and IDs on other HTML tags are outside this check. External and cross-file targets are unverified.';
  String auditFindingSource(
    String line,
    String target, {
    required bool selected,
  }) => selected
      ? (zh ? '选区第 $line 行 · $target' : 'Selection line $line · $target')
      : (zh ? '第 $line 行 · $target' : 'Line $line · $target');
  String auditFindingResult(
    ReferenceStatus status, {
    required bool selected,
  }) => switch (status) {
    ReferenceStatus.pending =>
      zh ? '待核实 · 等待后续区间' : 'Pending · Awaiting later ranges',
    ReferenceStatus.resolved => zh ? '已找到目标' : 'Target found',
    ReferenceStatus.missing =>
      selected
          ? (zh
                ? '选区内未找到 · 可附加全文核对'
                : 'Missing within the selection · Attach the full document to verify')
          : (zh
                ? '缺失 · 核对目标名称和定义'
                : 'Missing · Check the target name and definition'),
    ReferenceStatus.ambiguous =>
      zh ? '歧义 · 核对重复的目标定义' : 'Ambiguous · Check duplicate target definitions',
    ReferenceStatus.unverified =>
      zh ? '未核实 · 请另行核对目标' : 'Unverified · Check the target separately',
  };
  String get auditObservations => zh ? '已记录的观察' : 'Recorded observations';
  String get auditConclusions => zh ? '语义核查汇总' : 'Semantic check summary';
}
