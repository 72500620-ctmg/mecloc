import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mecloc/services/open_street_map_service.dart';
import 'package:mecloc/services/workshop_discovery_service.dart';

const center = LatLng(-19.92, -43.94);

http.Response overpass(LatLng point) => http.Response(
    jsonEncode({
      'elements': [
        {
          'type': 'node',
          'id': 1,
          'lat': point.latitude,
          'lon': point.longitude,
          'tags': {'shop': 'car_repair', 'name': 'Oficina'}
        }
      ]
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

http.Response photon(List<dynamic> features) =>
    http.Response(jsonEncode({'features': features}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('recuo do servidor é zerado após uma resposta válida', () async {
    final primary = WorkshopDiscoveryService.endpoints.first;
    var now = DateTime(2026, 11, 16, 10);
    var failPrimary = true;
    var primaryCalls = 0;
    final service = OpenStreetMapService(
        now: () => now,
        minimumRequestInterval: Duration.zero,
        client: MockClient((request) async {
          final isPrimary = request.url.toString() == primary;
          if (isPrimary) primaryCalls++;
          if (isPrimary && failPrimary) return http.Response('erro', 503);
          final match = RegExp(r'around:\d+,(-?[\d.]+),(-?[\d.]+)')
              .firstMatch(request.bodyFields['data']!)!;
          return overpass(
              LatLng(double.parse(match[1]!), double.parse(match[2]!)));
        }));
    addTearDown(service.dispose);
    LatLng area(int i) => LatLng(center.latitude + i * 0.3, center.longitude);

    await service.searchNearbyWorkshops(area(0)); // 1ª falha: recuo de 60 s
    expect(primaryCalls, 1);
    now = now.add(const Duration(seconds: 61));
    failPrimary = false;
    await service.searchNearbyWorkshops(area(1)); // sucesso zera o contador
    expect(primaryCalls, 2);
    failPrimary = true;
    await service.searchNearbyWorkshops(area(2)); // falha conta como a 1ª
    expect(primaryCalls, 3);
    now = now.add(const Duration(seconds: 61));
    failPrimary = false;
    await service.searchNearbyWorkshops(area(3));
    expect(primaryCalls, 4,
        reason: 'sem o reset, a 2ª falha bloquearia o servidor por 120 s');
  });

  test('busca por nome não espera um Overpass travado', () async {
    final hung = Completer<http.Response>();
    final service = OpenStreetMapService(
        minimumRequestInterval: Duration.zero,
        client: MockClient((request) async {
          if (request.method == 'POST') return hung.future;
          if (request.url.host.contains('photon')) {
            return photon([
              {
                'geometry': {
                  'coordinates': [center.longitude, center.latitude]
                },
                'properties': {
                  'osm_type': 'N',
                  'osm_id': 5,
                  'osm_key': 'shop',
                  'osm_value': 'car_repair',
                  'name': 'Oficina do João',
                  'countrycode': 'BR'
                }
              }
            ]);
          }
          return http.Response('[]', 200);
        }));
    addTearDown(() {
      service.dispose();
      if (!hung.isCompleted) hung.complete(http.Response('erro', 503));
    });
    final watch = Stopwatch()..start();
    final result = await service.searchWorkshopsByName('ofcina joao', center);
    expect(result.single.id, 'osm:node:5');
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
  });

  test('servidores de busca têm filas independentes', () async {
    // O Nominatim lento não pode atrasar a consulta ao Overpass.
    final nominatim = Completer<http.Response>();
    final service = OpenStreetMapService(
        client: MockClient((request) async {
      if (request.url.host.contains('nominatim')) return nominatim.future;
      if (request.method == 'POST') return overpass(center);
      return photon(const []);
    }));
    addTearDown(service.dispose);
    final geocode = service.geocodeCity('Contagem').catchError((_) => center);
    final watch = Stopwatch()..start();
    final result = await service.searchNearbyWorkshops(center);
    expect(result, hasLength(1));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    nominatim.complete(http.Response('[]', 200));
    await geocode;
  });
}
