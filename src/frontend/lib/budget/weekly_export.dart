import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../finance/finance_tokens.dart';
import '../pantry/pantry_repository.dart' show isoDate;
import 'budget_repository.dart';

const _forest = PdfColor.fromInt(0xFF234B38);
const _moss = PdfColor.fromInt(0xFF6F8265);
const _clay = PdfColor.fromInt(0xFF8A3D21);
const _slate = PdfColor.fromInt(0xFF354C60);
const _ink = PdfColor.fromInt(0xFF20251F);
const _muted = PdfColor.fromInt(0xFF4F5B52);
const _sage = PdfColor.fromInt(0xFFEDF2ED);
const _claySurface = PdfColor.fromInt(0xFFFBE7DC);
const _hairline = PdfColor.fromInt(0xFFE4E0D8);

/// The weekly review as an A4 report.
Future<Uint8List> weeklyReviewPdf(
  WeeklyReview review, {
  required String household,
}) async {
  final document = pw.Document(
    title: 'Evaluasi mingguan ${review.label}',
    creator: 'Rumpun',
    theme: pw.ThemeData.withFont(
      base: pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSans-Regular.ttf'),
      ),
      bold: pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSans-Bold.ttf'),
      ),
    ).copyWith(defaultTextStyle: const pw.TextStyle(fontSize: 10, color: _ink)),
  );
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(44, 40, 44, 36),
      footer: (context) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          _small('Dibuat dengan Rumpun, ${formatShortDate(DateTime.now())}'),
          _small('${context.pageNumber} / ${context.pagesCount}'),
        ],
      ),
      build: (_) => [
        pw.Text(household, style: const pw.TextStyle(color: _muted)),
        pw.Text(
          'Evaluasi belanja ${review.label}',
          style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
        ),
        if (!review.complete)
          _small('Minggu ini belum selesai. Angka masih bisa berubah.'),
        pw.SizedBox(height: 14),
        _summary(review),
        pw.SizedBox(height: 18),
        _dailyChart(review),
        ..._findings('Yang berjalan baik', _forest, review.wentWell),
        ..._findings('Yang meleset', _clay, review.wentWrong),
        ..._findings('Yang perlu dijaga', _slate, review.watch),
        // Keeps the heading and its table together.
        pw.NewPage(freeSpace: 90),
        pw.SizedBox(height: 18),
        _heading('Per pos', _ink),
        pw.SizedBox(height: 6),
        _potTable(review),
        if (review.topTransactions.isNotEmpty) ...[
          pw.NewPage(freeSpace: 90),
          pw.SizedBox(height: 18),
          _heading('Belanja terbesar', _ink),
          pw.SizedBox(height: 6),
          _topTable(review),
        ],
        pw.SizedBox(height: 14),
        _small(
          'Jatah mingguan dihitung dari anggaran yang berlaku saat laporan dibuat, dibagi rata per hari.'
          '${review.otherCurrencies.isEmpty ? '' : ' Belum termasuk belanja dalam mata uang lain: ${review.otherCurrencies.map((m) => m.format()).join(', ')}.'}',
        ),
      ],
    ),
  );
  return document.save();
}

pw.Widget _small(String text) =>
    pw.Text(text, style: const pw.TextStyle(fontSize: 8.5, color: _muted));

pw.Widget _heading(String text, PdfColor color) => pw.Text(
  text,
  style: pw.TextStyle(
    fontSize: 13,
    fontWeight: pw.FontWeight.bold,
    color: color,
  ),
);

pw.Widget _summary(WeeklyReview review) {
  pw.Widget figure(String label, String value) => pw.Expanded(
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        _small(label),
        pw.SizedBox(height: 1),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: 12.5,
            color: _slate,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
      ],
    ),
  );
  return pw.Container(
    padding: const pw.EdgeInsets.all(14),
    decoration: pw.BoxDecoration(
      color: review.verdict == 'good' ? _sage : _claySurface,
      borderRadius: pw.BorderRadius.circular(10),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          review.headline,
          style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 10),
        pw.Row(
          children: [
            figure('Terpakai', review.money(review.spentAtomic).format()),
            figure('Jatah', review.money(review.shareAtomic).format()),
            if (review.previousAtomic case final previous?)
              figure('Minggu sebelumnya', review.money(previous).format()),
            figure(
              formatMonthLabel(review.month),
              '${review.money(review.monthSpentAtomic).compact} / ${review.money(review.monthLimitAtomic).compact}',
            ),
          ],
        ),
      ],
    ),
  );
}

pw.Widget _dailyChart(WeeklyReview review) {
  const plot = 84.0;
  final share = review.dailyShareAtomic;
  final peak = math.max(
    review.days.fold(0, (top, day) => math.max(top, day.spentAtomic)),
    math.max(share, 1),
  );
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      _heading('Belanja per hari', _ink),
      _small('Garis: jatah rata-rata ${review.money(share).format()} per hari'),
      pw.SizedBox(height: 16),
      pw.SizedBox(
        height: plot,
        child: pw.Stack(
          overflow: pw.Overflow.visible,
          children: [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                for (final day in review.days)
                  pw.Expanded(
                    child: pw.Container(
                      height: plot,
                      alignment: pw.Alignment.bottomCenter,
                      child: pw.Container(
                        width: 34,
                        height: day.spentAtomic <= 0
                            ? 1
                            : math.max(3, plot * day.spentAtomic / peak),
                        decoration: pw.BoxDecoration(
                          color: day.spentAtomic <= 0 ? _hairline : _moss,
                          borderRadius: const pw.BorderRadius.vertical(
                            top: pw.Radius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            pw.Positioned(
              left: 0,
              right: 0,
              bottom: plot * share / peak,
              child: pw.Container(height: 1, color: _ink),
            ),
          ],
        ),
      ),
      pw.SizedBox(height: 4),
      pw.Row(
        children: [
          for (final day in review.days)
            pw.Expanded(
              child: pw.Column(
                children: [
                  _small(day.label),
                  _small(
                    day.future ? '-' : review.money(day.spentAtomic).compact,
                  ),
                ],
              ),
            ),
        ],
      ),
    ],
  );
}

List<pw.Widget> _findings(
  String title,
  PdfColor color,
  List<ReviewFinding> findings,
) => findings.isEmpty
    ? const []
    : [
        pw.SizedBox(height: 16),
        _heading(title, color),
        for (final finding in findings)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 5),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  finding.title,
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                ),
                pw.Text(
                  finding.detail,
                  style: const pw.TextStyle(color: _muted),
                ),
              ],
            ),
          ),
      ];

pw.Widget _potTable(WeeklyReview review) => _table(
  headers: ['Pos', 'Minggu ini', 'Jatah', 'Bulan ini', 'Batas', 'Status'],
  widths: const [2.4, 1.7, 1.6, 1.8, 1.8, 1.7],
  rows: [
    for (final pot in review.pots)
      [
        pot.name,
        review.money(pot.spentAtomic).format(),
        pot.kind == PotKind.daily
            ? review.money(pot.shareAtomic).format()
            : 'bulanan',
        review.money(pot.monthSpentAtomic).format(),
        review.money(pot.monthLimitAtomic).format(),
        pot.statusLabel,
      ],
  ],
  flagged: [for (final pot in review.pots) pot.flagged],
);

pw.Widget _topTable(WeeklyReview review) => _table(
  headers: ['Tanggal', 'Keterangan', 'Pos', 'Jumlah'],
  widths: const [1.3, 3.6, 2, 1.7],
  rows: [
    for (final entry in review.topTransactions)
      [
        formatShortDate(entry.date),
        entry.description,
        entry.potName,
        review.money(entry.amountAtomic).format(),
      ],
  ],
);

pw.Widget _table({
  required List<String> headers,
  required List<double> widths,
  required List<List<String>> rows,
  List<bool>? flagged,
}) => pw.Table(
  columnWidths: {
    for (var i = 0; i < widths.length; i++) i: pw.FlexColumnWidth(widths[i]),
  },
  border: const pw.TableBorder(
    horizontalInside: pw.BorderSide(color: _hairline, width: 0.7),
    bottom: pw.BorderSide(color: _hairline, width: 0.7),
  ),
  children: [
    pw.TableRow(
      repeat: true,
      children: [
        for (final header in headers)
          pw.Padding(
            padding: const pw.EdgeInsets.only(right: 6, bottom: 4),
            child: _small(header),
          ),
      ],
    ),
    for (var i = 0; i < rows.length; i++)
      pw.TableRow(
        children: [
          for (var column = 0; column < rows[i].length; column++)
            pw.Padding(
              padding: const pw.EdgeInsets.only(right: 6, top: 4, bottom: 4),
              child: pw.Text(
                rows[i][column],
                style: pw.TextStyle(
                  fontSize: 9,
                  color: (flagged?[i] ?? false) && column == rows[i].length - 1
                      ? _clay
                      : _ink,
                  fontWeight: column == 0 ? pw.FontWeight.bold : null,
                ),
              ),
            ),
        ],
      ),
  ],
);

/// The same week as rows for a spreadsheet, amounts as plain numbers.
List<int> weeklyReviewCsv(WeeklyReview review) {
  num amount(int atomic) =>
      review.minorUnit == 0 ? atomic : atomic / math.pow(10, review.minorUnit);
  final rows = <List<Object>>[
    ['Minggu', isoDate(review.start), isoDate(review.end)],
    ['Mata uang', review.currency],
    ['Ringkasan', review.headline],
    [],
    [
      'Pos',
      'Minggu ini',
      'Jatah minggu',
      'Minggu sebelumnya',
      'Bulan ini',
      'Batas bulan',
      'Status',
    ],
    for (final pot in review.pots)
      [
        pot.name,
        amount(pot.spentAtomic),
        amount(pot.shareAtomic),
        amount(pot.previousAtomic),
        amount(pot.monthSpentAtomic),
        amount(pot.monthLimitAtomic),
        pot.statusLabel,
      ],
    [
      'Total',
      amount(review.spentAtomic),
      amount(review.shareAtomic),
      review.previousAtomic == null ? '' : amount(review.previousAtomic!),
      amount(review.monthSpentAtomic),
      amount(review.monthLimitAtomic),
      '',
    ],
    [],
    ['Tanggal', 'Pengeluaran'],
    for (final day in review.days)
      if (!day.future) [isoDate(day.date), amount(day.spentAtomic)],
    [],
    ['Belanja terbesar', 'Tanggal', 'Pos', 'Jumlah'],
    for (final entry in review.topTransactions)
      [
        entry.description,
        isoDate(entry.date),
        entry.potName,
        amount(entry.amountAtomic),
      ],
    [],
    ['Catatan', 'Judul', 'Rincian'],
    for (final (group, findings) in [
      ('Berjalan baik', review.wentWell),
      ('Meleset', review.wentWrong),
      ('Perlu dijaga', review.watch),
    ])
      for (final finding in findings) [group, finding.title, finding.detail],
  ];
  // Excel needs the byte order mark to read the file as UTF-8.
  return utf8.encode(
    '\uFEFF${rows.map((row) => row.map(_csvCell).join(',')).join('\r\n')}\r\n',
  );
}

String _csvCell(Object value) {
  if (value is num) return '$value';
  var text = '$value';
  // A merchant name from an email must not run as a spreadsheet formula.
  if (text.startsWith(RegExp(r'[=+\-@\t\r]'))) text = "'$text";
  return text.contains(RegExp('[",\r\n]'))
      ? '"${text.replaceAll('"', '""')}"'
      : text;
}
