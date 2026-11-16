import 'package:flutter_test/flutter_test.dart';
import 'package:mecloc/utils/opening_hours.dart';

void main() {
  // 16/11/2026 é uma segunda-feira.
  DateTime at(int day, int hour, [int minute = 0]) =>
      DateTime(2026, 11, day, hour, minute);

  test('formato OSM com faixas de dias, listas e exceções', () {
    const spec = 'Mo-Fr 08:00-12:00,13:30-18:00; Sa 08:00-12:00; Su off';
    expect(isOpenAt(spec, at(16, 9)), isTrue);
    expect(isOpenAt(spec, at(16, 12, 30)), isFalse);
    expect(isOpenAt(spec, at(16, 17, 59)), isTrue);
    expect(isOpenAt(spec, at(16, 18)), isFalse);
    expect(isOpenAt(spec, at(21, 11)), isTrue); // sábado
    expect(isOpenAt(spec, at(21, 14)), isFalse);
    expect(isOpenAt(spec, at(22, 10)), isFalse); // domingo
  });

  test('24/7, virada de dia e dias sem regra', () {
    expect(isOpenAt('24/7', at(22, 3)), isTrue);
    expect(isOpenAt('Fr,Sa 20:00-02:00', at(20, 23)), isTrue);
    expect(isOpenAt('Fr,Sa 20:00-02:00', at(20, 19)), isFalse);
    expect(isOpenAt('Mo-Fr 08:00-18:00', at(22, 10)), isFalse);
    expect(isOpenAt('08:00-18:00', at(22, 10)), isTrue);
  });

  test('texto em português usado nos cadastros do app', () {
    expect(isOpenAt('Segunda a Sexta: 08:00 - 18:00', at(16, 10)), isTrue);
    expect(isOpenAt('Segunda a Sexta, 08:00 - 18:00', at(21, 10)), isFalse);
    expect(isOpenAt('Segunda a Sábado 07:30-17:00', at(21, 8)), isTrue);
  });

  test('horário desconhecido ou fora do subconjunto não vira "fechado"', () {
    expect(isOpenAt(null, at(16, 10)), isNull);
    expect(isOpenAt('', at(16, 10)), isNull);
    expect(isOpenAt('Horário não informado', at(16, 10)), isNull);
    expect(isOpenAt('sunrise-sunset', at(16, 10)), isNull);
    expect(isOpenAt('Atendemos com hora marcada', at(16, 10)), isNull);
  });
}
