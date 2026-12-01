import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';

List<Map<String, Object>> _parseFileToWorkbook(Map<String, Object> input) {
  final fileName = input['fileName'] as String;
  final bytes = input['bytes'] as Uint8List;
  final lowerName = fileName.toLowerCase();
  if (lowerName.endsWith('.xlsx')) {
    final excel = Excel.decodeBytes(bytes);
    final allSheets = <Map<String, Object>>[];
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
      allSheets.add({'name': tableName, 'rows': rows});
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
  return [
    {'name': 'CSV', 'rows': rows},
  ];
}

class ParsedWorkbookSheet {
  const ParsedWorkbookSheet({required this.name, required this.rows});

  final String name;
  final List<List<String>> rows;
}

class ExcelParser {
  const ExcelParser._();

  static Future<List<ParsedWorkbookSheet>> parseWorkbook(
    String fileName,
    Uint8List bytes,
  ) async {
    final parsed = await compute(_parseFileToWorkbook, {
      'fileName': fileName,
      'bytes': bytes,
    });
    return parsed.map((sheet) {
      final rows = (sheet['rows'] as List)
          .map((row) => (row as List).map((cell) => cell.toString()).toList())
          .toList();
      return ParsedWorkbookSheet(name: sheet['name'] as String, rows: rows);
    }).toList();
  }

  static Future<List<List<List<String>>>> parseFileToSheets(
    String fileName,
    Uint8List bytes,
  ) async {
    final workbook = await parseWorkbook(fileName, bytes);
    return workbook.map((sheet) => sheet.rows).toList();
  }
}
