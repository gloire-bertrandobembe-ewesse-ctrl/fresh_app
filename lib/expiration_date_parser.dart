List<DateTime> extractExpirationDateCandidates(String text) {
  final candidates = <DateTime>{};
  final matches = RegExp(
    r'(?<!\d)\d{1,4}(?:\s*[./-]\s*\d{1,4}){1,2}(?!\d)',
  ).allMatches(text);

  for (final match in matches) {
    final parts = match.group(0)!.split(RegExp(r'\s*[./-]\s*'));
    if (parts.length == 2) {
      final month = int.tryParse(parts[0]);
      final year = parts[1].length == 4 ? int.tryParse(parts[1]) : null;
      if (month == null ||
          year == null ||
          month < 1 ||
          month > 12 ||
          year < 2000 ||
          year > 2100) {
        continue;
      }
      candidates.add(DateTime(year, month + 1, 0));
      continue;
    }

    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    final third = int.tryParse(parts[2]);
    if (first == null || second == null || third == null) continue;

    final year = parts[0].length == 4 ? first : _normalizeYear(parts[2]);
    final month = second;
    final day = parts[0].length == 4 ? third : first;
    if (year == null || year < 2000 || year > 2100) continue;

    final date = DateTime(year, month, day);
    if (date.year == year && date.month == month && date.day == day) {
      candidates.add(date);
    }
  }

  return candidates.toList()..sort();
}

int? _normalizeYear(String value) {
  final year = int.tryParse(value);
  if (year == null) return null;
  if (value.length != 2) return year;
  return year <= 49 ? 2000 + year : 1900 + year;
}
