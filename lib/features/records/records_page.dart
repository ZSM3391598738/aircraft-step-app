import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/app_core.dart';
import '../../core/platform_cap.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/session_repo.dart';
import '../report/report_service.dart';

/// P3 记录列表页
class RecordsPage extends StatefulWidget {
  final int? sessionId;

  const RecordsPage({super.key, this.sessionId});

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  MeasurementSession? _session;
  List<MeasurementRecord> _records = const [];
  SessionSummary _summary = SessionSummary.empty;

  /// 全部历史会话（供切换）
  List<MeasurementSession> _sessions = const [];

  /// 用户手动选中的历史会话 id；为空表示跟随当前会话
  int? _selectedSid;

  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);

    // 优先看用户选中的历史会话，其次看当前会话，最后退回最新一次。
    // 没有这条优先级，电脑上就永远只能看到最后一次检测，
    // 之前保存的记录虽然还在库里，却打不开、也重新导不出报告。
    int? sid = _selectedSid ?? widget.sessionId ?? AppCore.i.sessionId;
    final sessions = await SessionRepo.listSessions(limit: 200);
    if (sid == null && sessions.isNotEmpty) sid = sessions.first.id;

    if (sid == null) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _session = null;
        _sessions = sessions;
      });
      return;
    }

    MeasurementSession? session;
    for (final s in sessions) {
      if (s.id == sid) {
        session = s;
        break;
      }
    }

    final records = await SessionRepo.listRecords(sid);
    final summary = await SessionRepo.summary(sid);

    if (!mounted) return;
    setState(() {
      _session = session;
      _records = records;
      _summary = summary;
      _sessions = sessions;
      _loading = false;
    });
  }

  /// 切换历史会话
  ///
  /// 电脑端一天可能测几十个工件，第二天复检、或客户要求重出一份
  /// 上周的报告，都得靠这个入口，否则记录存了等于没存。
  Future<void> _pickSession() async {
    final sessions = _sessions.isNotEmpty
        ? _sessions
        : await SessionRepo.listSessions(limit: 200);
    if (!mounted) return;
    if (sessions.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('还没有任何检测记录')),
      );
      return;
    }

    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.6,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                child: Row(
                  children: [
                    const Text(
                      '历史检测记录',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '共 ${sessions.length} 次',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSub,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.separated(
                  itemCount: sessions.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (c, i) {
                    final s = sessions[i];
                    final cur = s.id == _session?.id;
                    final demo = s.deviceSn.startsWith('DEMO');
                    return ListTile(
                      dense: true,
                      selected: cur,
                      leading: Icon(
                        demo
                            ? Icons.science_outlined
                            : Icons.assignment_outlined,
                        color: cur ? AppColors.accent : AppColors.textSub,
                      ),
                      title: Text(
                        '工件 ${s.workOrder}',
                        style: const TextStyle(fontSize: 14),
                      ),
                      subtitle: Text(
                        '${DateFormat('MM-dd HH:mm').format(s.startedAt)}'
                        ' · ${s.operator}'
                        '${demo ? ' · 演示' : ''}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      trailing: cur
                          ? const Icon(
                              Icons.check,
                              size: 18,
                              color: AppColors.accent,
                            )
                          : null,
                      onTap: () => Navigator.pop(ctx, s.id),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (picked == null || picked == _session?.id) return;
    setState(() => _selectedSid = picked);
    await _load();
  }

  Future<void> _export() async {
    final session = _session;
    if (session == null || _records.isEmpty) return;

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.card,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.print_outlined),
              title: const Text('打印报告'),
              subtitle: const Text('调用系统打印，可选 WiFi 打印机'),
              onTap: () => Navigator.pop(ctx, 'print'),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(PlatformCap.isWindows ? '保存 PDF' : '保存 / 分享 PDF'),
              subtitle: Text(
                PlatformCap.isWindows
                    ? '保存到「文档/阶差检测报告」并打开该文件夹'
                    : '另存到手机，或通过微信、邮件发送',
              ),
              onTap: () => Navigator.pop(ctx, 'pdf'),
            ),
            ListTile(
              leading: const Icon(Icons.table_chart_outlined),
              title: const Text('导出 CSV'),
              subtitle: Text(
                PlatformCap.isWindows
                    ? '保存到同一目录，可直接用 Excel 打开'
                    : '用 Excel 打开做二次统计',
              ),
              onTap: () => Navigator.pop(ctx, 'csv'),
            ),
          ],
        ),
      ),
    );

    if (action == null) return;

    setState(() => _busy = true);
    try {
      final fileName =
          '阶差检测_${session.workOrder}_${DateFormat('yyyyMMdd_HHmm').format(session.startedAt)}';

      if (action == 'csv') {
        final savedDir = await ReportService.exportCsv(
          session: session,
          records: _records,
          summary: _summary,
        );
        _toastSaved(savedDir);
      } else {
        final bytes = await ReportService.buildPdf(
          session: session,
          records: _records,
          summary: _summary,
        );
        if (action == 'print') {
          await ReportService.printPdf(bytes, fileName);
        } else {
          final savedDir =
              await ReportService.sharePdf(bytes, '$fileName.pdf');
          _toastSaved(savedDir);
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 桌面端保存后提示文件位置；手机端走分享面板，无需提示
  void _toastSaved(String? dir) {
    if (dir == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已保存到 $dir')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final df = DateFormat('yyyy-MM-dd HH:mm');

    return Scaffold(
      appBar: AppBar(
        title: const Text('检测记录'),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: '切换历史记录',
            onPressed: _pickSession,
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : session == null
              ? const Center(
                  child: Text(
                    '暂无检测记录',
                    style: TextStyle(color: AppColors.textSub),
                  ),
                )
              : Column(
                  children: [
                    _SummaryCard(
                      session: session,
                      summary: _summary,
                      startedText: df.format(session.startedAt),
                    ),
                    Expanded(
                      child: _records.isEmpty
                          ? const Center(
                              child: Text(
                                '本次没有记录（按「确认记录」后才会写入）',
                                style: TextStyle(color: AppColors.textSub),
                              ),
                            )
                          : ListView.separated(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 4, 16, 16),
                              itemCount: _records.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (context, i) {
                                final r = _records[i];
                                // 归零数据用蓝色「归零」标记，不参与合格/超差判定
                                final badgeColor = r.isZero
                                    ? AppColors.accent
                                    : (r.isNg ? AppColors.ng : AppColors.ok);
                                final badgeText = r.isZero
                                    ? '归零'
                                    : (r.isNg ? '超差' : '合格');
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.card,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: r.isNg
                                          ? AppColors.ng.withOpacity(0.55)
                                          : AppColors.line,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 46,
                                        child: Text(
                                          '#${r.seq}',
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: AppColors.textSub,
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: Text(
                                          DateFormat('HH:mm:ss').format(r.ts),
                                          style: const TextStyle(
                                            fontSize: 13,
                                            color: AppColors.textSub,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '${r.value >= 0 ? '+' : ''}'
                                        '${r.value.toStringAsFixed(3)}',
                                        style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w600,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ],
                                          color: badgeColor,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color:
                                              badgeColor.withOpacity(0.15),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          badgeText,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: badgeColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                        child: SizedBox(
                          height: 56,
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed:
                                (_busy || _records.isEmpty) ? null : _export,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.ios_share),
                            label: const Text(
                              '导出报告',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final MeasurementSession session;
  final SessionSummary summary;
  final String startedText;

  const _SummaryCard({
    required this.session,
    required this.summary,
    required this.startedText,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '工件 ${session.workOrder}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    // 演示数据单独标记，避免与真实检测记录混淆
                    if (session.deviceSn.startsWith('DEMO')) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF59E0B).withOpacity(0.18),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          '演示',
                          style: TextStyle(
                            fontSize: 10,
                            color: Color(0xFFF59E0B),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: (summary.passed ? AppColors.ok : AppColors.ng)
                      .withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  summary.passed ? '合格' : '不合格',
                  style: TextStyle(
                    fontSize: 12,
                    color: summary.passed ? AppColors.ok : AppColors.ng,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '操作者 ${session.operator} · $startedText',
            style: const TextStyle(fontSize: 12, color: AppColors.textSub),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _metric('确认点数', '${summary.total}', AppColors.accent),
              _metric('合格', '${summary.okCount}', AppColors.ok),
              _metric('超差', '${summary.ngCount}',
                  summary.ngCount > 0 ? AppColors.ng : AppColors.textSub),
              _metric(
                '极值',
                '${summary.maxValue.toStringAsFixed(2)}/'
                    '${summary.minValue.toStringAsFixed(2)}',
                AppColors.textSub,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, Color color) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: AppColors.textSub),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
