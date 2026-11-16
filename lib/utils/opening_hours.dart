/// Interpretação do subconjunto mais comum do formato `opening_hours` do
/// OpenStreetMap (ex.: `Mo-Fr 08:00-18:00; Sa 08:00-12:00; Su off`) e de
/// textos simples em português (ex.: `Segunda a Sexta: 08:00 - 18:00`).
///
/// Devolve `null` quando o horário é desconhecido ou usa regras fora do
/// subconjunto: é melhor não exibir nada do que afirmar "Fechado" sem saber.
bool? isOpenAt(String? spec, DateTime when) {
  final text = _normalize(spec ?? '');
  if (text.isEmpty) return null;
  if (text == '24/7') return true;
  const days = ['mo', 'tu', 'we', 'th', 'fr', 'sa', 'su'];
  final today = when.weekday - 1;
  final minute = when.hour * 60 + when.minute;
  bool? open;
  var parsedAny = false;
  for (final rawRule in text.split(';')) {
    final rule = rawRule.trim();
    if (rule.isEmpty) continue;
    final split = RegExp(r'^([a-z,\- ]*?)\s*(\d.*|off|closed)$').firstMatch(rule);
    if (split == null) return null;
    final dayPart = split[1]!.replaceAll(' ', '');
    final timePart = split[2]!.replaceAll(' ', '');
    final covered = <int>{};
    if (dayPart.isEmpty) {
      covered.addAll([0, 1, 2, 3, 4, 5, 6]);
    } else {
      for (final item in dayPart.split(',')) {
        if (item == 'ph' || item.isEmpty) continue; // feriados: ignorados
        final range = item.split('-');
        final from = days.indexOf(range.first);
        final to = days.indexOf(range.last);
        if (from < 0 || to < 0 || range.length > 2) return null;
        for (var d = from;; d = (d + 1) % 7) {
          covered.add(d);
          if (d == to) break;
        }
      }
    }
    final intervals = <(int, int)>[];
    if (timePart != 'off' && timePart != 'closed') {
      for (final item in timePart.split(',')) {
        final m = RegExp(r'^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})$').firstMatch(item);
        if (m == null) return null;
        intervals.add((
          int.parse(m[1]!) * 60 + int.parse(m[2]!),
          int.parse(m[3]!) * 60 + int.parse(m[4]!)
        ));
      }
    }
    parsedAny = true;
    // Regras posteriores substituem as anteriores para os dias que cobrem.
    if (covered.contains(today)) {
      open = intervals.any((i) => i.$2 > i.$1
          ? minute >= i.$1 && minute < i.$2
          : minute >= i.$1 || minute < i.$2);
    }
  }
  if (!parsedAny) return null;
  // Dia sem regra, no formato OSM, é dia fechado.
  return open ?? false;
}

String _normalize(String value) {
  var text = value.toLowerCase().trim();
  const accents = {'á': 'a', 'ã': 'a', 'â': 'a', 'é': 'e', 'ê': 'e', 'ç': 'c'};
  accents.forEach((from, to) => text = text.replaceAll(from, to));
  if (text.contains('nao informado')) return '';
  const names = {
    'segunda': 'mo',
    'terca': 'tu',
    'quarta': 'we',
    'quinta': 'th',
    'sexta': 'fr',
    'sabado': 'sa',
    'domingo': 'su',
  };
  names.forEach((name, code) =>
      text = text.replaceAll(RegExp('$name(s)?(-feira)?'), code));
  const d = '(mo|tu|we|th|fr|sa|su)';
  return text
      .replaceAllMapped(
          RegExp('$d\\s+(a|ate)\\s+$d'), (m) => '${m[1]}-${m[3]}')
      .replaceAllMapped(RegExp('$d\\s+e\\s+$d'), (m) => '${m[1]},${m[2]}')
      .replaceAllMapped(RegExp('$d\\s*[:,]\\s*(?=\\d)'), (m) => '${m[1]} ')
      .replaceAll(RegExp(r'\s*-\s*'), '-')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
