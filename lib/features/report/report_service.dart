import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/platform_cap.dart';
import '../../data/models.dart';

/// 报告生成：PDF / CSV / 系统打印
///
/// 中文显示说明：
/// PDF 内置字体不含中文，必须加载中文字体。
/// 正式包依赖 assets/fonts/NotoSansSC-Regular.ttf（离线可用）。
/// 该文件为 Noto Sans SC Regular 子集化版本：覆盖 GBK 全集（21893 字）
/// + ASCII + 常用符号，体积约 7.3MB。
/// 若资源缺失会退回在线字体，现场无网则失败，因此发布前必须确认该文件已打包。
class ReportService {
  static const String _fontAsset = 'assets/fonts/NotoSansSC-Regular.ttf';

  /// 字体文件正常应在 7MB 量级，低于此值说明打包异常
  static const int _fontMinBytes = 200000;

  static pw.Font? _cachedFont;

  static Future<pw.Font> _font() async {
    if (_cachedFont != null) return _cachedFont!;
    try {
      final data = await rootBundle.load(_fontAsset);
      if (data.lengthInBytes < _fontMinBytes) {
        throw StateError(
          '字体资源异常，仅 ${data.lengthInBytes} 字节，可能未正确打包',
        );
      }
      _cachedFont = pw.Font.ttf(data);
    } catch (_) {
      // 兜底：走在线字体（需联网）。车间无网时此处会失败，
      // 所以正式发布必须保证本地字体已打进包内。
      _cachedFont = await PdfGoogleFonts.notoSansSCRegular();
    }
    return _cachedFont!;
  }

  /// 生成 A4 检测报告
  static Future<Uint8List> buildPdf({
    required MeasurementSession session,
    required List<MeasurementRecord> records,
    required SessionSummary summary,
  }) async {
    final font = await _font();
    final doc = pw.Document();
    final df = DateFormat('yyyy-MM-dd HH:mm:ss');
    final tf = DateFormat('MM-dd HH:mm:ss');
    final nf = NumberFormat('0.000');

    String signed(double v) => '${v >= 0 ? '+' : ''}${nf.format(v)}';

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 30),
        theme: pw.ThemeData.withFont(base: font, bold: font),
        footer: (ctx) => pw.Container(
          alignment: pw.Alignment.centerRight,
          margin: const pw.EdgeInsets.only(top: 8),
          child: pw.Text(
            '第 ${ctx.pageNumber} / ${ctx.pagesCount} 页',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
        ),
        build: (ctx) => [
          pw.Center(
            child: pw.Text(
              '飞机蒙皮连接件阶差检测报告',
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.SizedBox(height: 4),
          pw.Center(
            child: pw.Text(
              '智能 AI 阶差检测仪 · ${PlatformCap.isWindows ? '电脑端' : '手机端'}生成',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          ),
          // 演示数据必须显著标注，防止模拟记录被当成真实检测结果流出
          if (session.deviceSn.startsWith('DEMO')) ...[
            pw.SizedBox(height: 10),
            pw.Container(
              width: double.infinity,
              padding:
                  const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromInt(0xFFFFF3E0),
                border: pw.Border.all(
                  color: PdfColor.fromInt(0xFFE65100),
                  width: 1,
                ),
              ),
              child: pw.Text(
                '演示数据 · 本报告由模拟数据生成，不可作为验收或交付依据',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 10,
                  color: PdfColor.fromInt(0xFFBF360C),
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
          ],
          pw.SizedBox(height: 14),

          // 基本信息
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            columnWidths: const {
              0: pw.FlexColumnWidth(1.1),
              1: pw.FlexColumnWidth(1.9),
              2: pw.FlexColumnWidth(1.1),
              3: pw.FlexColumnWidth(1.9),
            },
            children: [
              _infoRow('工件编号', session.workOrder, '操作者', session.operator),
              _infoRow(
                '检测时间',
                df.format(session.startedAt),
                '设备序列号',
                session.deviceSn.isEmpty ? '—' : session.deviceSn,
              ),
              _infoRow(
                '固件版本',
                session.firmware.isEmpty ? '—' : session.firmware,
                '判定阈值',
                '±${nf.format(session.threshold)} mm',
              ),
              _infoRow(
                '记录点数',
                summary.zeroCount > 0
                    ? '${summary.total}（另有归零 ${summary.zeroCount}）'
                    : '${summary.total}',
                '总体结论',
                summary.passed ? '合格' : '不合格',
              ),
            ],
          ),

          pw.SizedBox(height: 14),

          // 汇总
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('总点数 ${summary.total}',
                    style: const pw.TextStyle(fontSize: 9)),
                pw.Text('合格 ${summary.okCount}',
                    style: const pw.TextStyle(fontSize: 9)),
                pw.Text('超差 ${summary.ngCount}',
                    style: pw.TextStyle(
                      fontSize: 9,
                      color: summary.ngCount > 0
                          ? PdfColors.red800
                          : PdfColors.black,
                    )),
                pw.Text('最大值 ${signed(summary.maxValue)} mm',
                    style: const pw.TextStyle(fontSize: 9)),
                pw.Text('最小值 ${signed(summary.minValue)} mm',
                    style: const pw.TextStyle(fontSize: 9)),
              ],
            ),
          ),

          pw.SizedBox(height: 10),

          // 明细表
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
            headerDecoration:
                const pw.BoxDecoration(color: PdfColors.grey300),
            headerStyle: pw.TextStyle(
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
            ),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            cellAlignment: pw.Alignment.center,
            cellAlignments: {
              0: pw.Alignment.center,
              1: pw.Alignment.center,
              2: pw.Alignment.centerRight,
              3: pw.Alignment.center,
            },
            columnWidths: const {
              0: pw.FlexColumnWidth(0.9),
              1: pw.FlexColumnWidth(2.2),
              2: pw.FlexColumnWidth(1.6),
              3: pw.FlexColumnWidth(1.2),
            },
            headers: ['序号', '时间', '测量值 (mm)', '判定'],
            data: records
                .map((r) => [
                      '${r.seq}',
                      tf.format(r.ts),
                      signed(r.value),
                      r.isZero ? '归零' : (r.isNg ? '超差' : '合格'),
                    ])
                .toList(),
          ),

          pw.SizedBox(height: 22),

          // 签字栏
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('检验员签字：________________',
                  style: const pw.TextStyle(fontSize: 10)),
              pw.Text('审核：________________',
                  style: const pw.TextStyle(fontSize: 10)),
              pw.Text('日期：________________',
                  style: const pw.TextStyle(fontSize: 10)),
            ],
          ),
          pw.SizedBox(height: 10),
          pw.Text(
            '本报告由检测仪${PlatformCap.isWindows ? '电脑端' : '手机端'}自动生成，数据未经人工修改。',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.TableRow _infoRow(
    String k1,
    String v1,
    String k2,
    String v2,
  ) {
    final keyStyle = pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold);
    final valStyle = const pw.TextStyle(fontSize: 9);
    pw.Widget cell(String text, pw.TextStyle style, {bool center = false}) =>
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          child: pw.Text(
            text,
            style: style,
            textAlign: center ? pw.TextAlign.center : pw.TextAlign.left,
          ),
        );
    return pw.TableRow(
      children: [
        cell(k1, keyStyle, center: true),
        cell(v1, valStyle),
        cell(k2, keyStyle, center: true),
        cell(v2, valStyle),
      ],
    );
  }

  /// 调用系统打印面板（可选择 WiFi 打印机或另存为 PDF）
  static Future<void> printPdf(Uint8List bytes, String jobName) async {
    await Printing.layoutPdf(
      name: jobName,
      onLayout: (_) async => bytes,
    );
  }

  /// 桌面端：把文件写进「文档/阶差检测报告」目录，返回目录路径
  ///
  /// 电脑上没有"分享"这个动作，用户要的是"文件在哪"，
  /// 所以直接落盘到固定目录并打开资源管理器，比调分享面板实用。
  static Future<String> _saveToDocuments(
    Uint8List bytes,
    String fileName,
  ) async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}阶差检测报告');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return dir.path;
  }

  /// 打开文件夹（explorer 正常退出也会返回非 0，不能据此判失败）
  static Future<void> _openFolder(String path) async {
    if (!PlatformCap.isWindows) return;
    try {
      await Process.run('explorer', [path], runInShell: true);
    } catch (_) {
      // 打不开文件夹不影响文件已保存这一事实
    }
  }

  /// 保存 / 分享 PDF
  ///
  /// 手机端走系统分享（微信、邮件、文件管理器）；
  /// 电脑端存到「文档/阶差检测报告」并打开该目录，返回目录路径供界面提示。
  static Future<String?> sharePdf(Uint8List bytes, String fileName) async {
    if (PlatformCap.isWindows) {
      final dir = await _saveToDocuments(bytes, fileName);
      await _openFolder(dir);
      return dir;
    }
    await Printing.sharePdf(bytes: bytes, filename: fileName);
    return null;
  }

  /// 导出 CSV
  ///
  /// 文件以 UTF-8 BOM 开头：Windows 版 Excel 打开无 BOM 的 UTF-8 CSV
  /// 会把中文识别成乱码，加上 BOM 后双击即可正常显示。
  /// 电脑端同样落盘到「文档/阶差检测报告」，返回目录路径。
  static Future<String?> exportCsv({
    required MeasurementSession session,
    required List<MeasurementRecord> records,
    required SessionSummary summary,
  }) async {
    final df = DateFormat('yyyy-MM-dd HH:mm:ss');

    /// 字段含逗号/引号/换行时按 CSV 规则加引号，避免列错位
    String cell(String v) {
      if (v.contains(',') || v.contains('"') || v.contains('\n')) {
        return '"${v.replaceAll('"', '""')}"';
      }
      return v;
    }

    final buf = StringBuffer();
    buf.writeln('飞机蒙皮连接件阶差检测报告');
    buf.writeln('工件编号,${cell(session.workOrder)}');
    buf.writeln('操作者,${cell(session.operator)}');
    buf.writeln('设备序列号,${cell(session.deviceSn)}');
    buf.writeln('固件版本,${cell(session.firmware)}');
    buf.writeln('检测时间,${df.format(session.startedAt)}');
    buf.writeln('判定阈值(mm),±${session.threshold.toStringAsFixed(3)}');
    buf.writeln(
        '汇总,总点数${summary.total},合格${summary.okCount},超差${summary.ngCount},归零${summary.zeroCount}');
    buf.writeln('最大值(mm),${summary.maxValue.toStringAsFixed(3)}');
    buf.writeln('最小值(mm),${summary.minValue.toStringAsFixed(3)}');
    buf.writeln('总体结论,${summary.passed ? "合格" : "不合格"}');
    buf.writeln('');
    buf.writeln('序号,时间,测量值(mm),判定');
    for (final r in records) {
      final verdict = r.isZero ? '归零' : (r.isNg ? '超差' : '合格');
      buf.writeln(
        '${r.seq},${df.format(r.ts)},${r.value.toStringAsFixed(3)},$verdict',
      );
    }

    // UTF-8 BOM + 正文
    final bytes = Uint8List.fromList(<int>[
      0xEF, 0xBB, 0xBF,
      ...utf8.encode(buf.toString()),
    ]);

    final name = '阶差检测_${session.workOrder}.csv';

    if (PlatformCap.isWindows) {
      final dir = await _saveToDocuments(bytes, name);
      await _openFolder(dir);
      return dir;
    }

    final tmp = await getTemporaryDirectory();
    final file = File('${tmp.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);

    await Share.shareXFiles(
      [XFile(file.path)],
      subject: '阶差检测报告',
    );
    return null;
  }
}
