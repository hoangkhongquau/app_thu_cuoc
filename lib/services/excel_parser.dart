import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';

List<List<List<String>>> _parseFileToSheets(Map<String, Object> input) {
  final fileName = input['fileName'] as String;
  final bytes = input['bytes'] as Uint8List;
  final lowerName = fileName.toLowerCase();
  if (lowerName.endsWith('.xlsx')) {
    final excel = Excel.decodeBytes(bytes);
    final allSheets = <List<List<String>>>[];
    for (final tableName in excel.tables.keys) {
      final sheet = excel.tables[tableName];
      if (sheet == null || sheet.rows.length < 2) continue;
      final rows = sheet.rows
          .map(
            (row) => row
                .map((cell) => cell?.value?.toString().trim() ?? '')
                .toList(),
          )
          .toList();
      allSheets.add(rows);
    }
    return allSheets;
  }

  final content = utf8.decode(bytes, allowMalformed: true);
  final rawRows = const CsvToListConverter(
    eol: '\n',
    shouldParseNumbers: false,
  ).convert(content.replaceAll('\r\n', '\n'));
  final rows = rawRows
      .map((row) => row.map((value) => value.toString().trim()).toList())
      .toList();
  return [rows];
}

class ExcelParser {
  const ExcelParser._();

  static Future<List<List<List<String>>>> parseFileToSheets(
    String fileName,
    Uint8List bytes,
  ) {
    return compute(_parseFileToSheets, {'fileName': fileName, 'bytes': bytes});
  }
}
