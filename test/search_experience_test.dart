import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mecloc/main.dart';
import 'package:mecloc/models/search_suggestion.dart';
import 'package:mecloc/models/workshop.dart';
import 'package:mecloc/models/workshop_search_result.dart';
import 'package:mecloc/providers/auth_provider.dart';
import 'package:mecloc/providers/quotes_provider.dart';
import 'package:mecloc/providers/theme_provider.dart';
import 'package:mecloc/providers/vehicle_provider.dart';
import 'package:mecloc/providers/workshop_provider.dart';
import 'package:mecloc/services/location_service.dart';
import 'package:mecloc/services/open_street_map_service.dart';
import 'package:mecloc/services/search_suggestion_service.dart';
import 'package:mecloc/utils/friendly_error.dart';
import 'package:mecloc/utils/marker_cluster.dart';
import 'package:mecloc/widgets/workshop_list_tile.dart';
import 'package:mecloc/widgets/workshop_pin_marker.dart';

const center = LatLng(-19.92, -43.94);

Workshop osm(int id, String name,
        {LatLng point = center,
        Map<String, dynamic> tags = const {'shop': 'car_repair'}}) =>
    Workshop.fromOverpassJson({
      'type': 'node',
      'id': id,
      'lat': point.latitude,
      'lon': point.longitude,
      'tags': {...tags, 'name': name},
    });

Map<String, dynamic> feature(int id, String key, String value, String name,
        {LatLng point = center, String? city, String country = 'BR'}) =>
    {
      'geometry': {
        'coordinates': [point.longitude, point.latitude]
      },
      'properties': {
        'osm_type': 'N',
        'osm_id': id,
        'osm_key': key,
        'osm_value': value,
        'name': name,
        'countrycode': country,
        if (city != null) 'city': city,
        'state': 'Minas Gerais',
      },
    };

http.Response photon(List<dynamic> features) =>
    http.Response(jsonEncode({'features': features}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});

class _Fake extends OpenStreetMapService {
  List<Workshop> nearby = [osm(1, 'Oficina João'), osm(2, 'Pneus Central')];
  List<Workshop> named = [];
  int nearbyCalls = 0;
  LatLng? lastCenter;
  int? lastRadius;
  String? geocoded;
  @override
  Future<LatLng> geocodeCity(String city) async {
    geocoded = city;
    return const LatLng(-19.93, -43.95);
  }

  @override
  Future<List<Workshop>> searchNearbyWorkshops(LatLng point,
      {int? radiusMeters,
      ({double south, double west, double north, double east})? boundingBox,
      bool automatic = false,
      bool forceRefresh = false,
      void Function(List<Workshop>)? onProgress}) async {
    nearbyCalls++;
    lastCenter = point;
    lastRadius = radiusMeters;
    return nearby;
  }

  @override
  Future<List<Workshop>> searchWorkshopsByName(
          String name, LatLng point) async =>
      WorkshopSearchResult(named, isComplete: false);
}

class _FixedLocation extends LocationService {
  @override
  Future<LatLng> getCurrentLocation() async => center;
}

SearchSuggestionService _noSuggestions() => SearchSuggestionService(
    client: MockClient((_) async => photon(const [])));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('digitar sem enviar não filtra a lista nem os marcadores',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final provider = WorkshopProvider(
        openStreetMapService: _Fake(), suggestionService: _noSuggestions());
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);
    await tester.pumpWidget(MultiProvider(providers: [
      ChangeNotifierProvider(create: (_) => ThemeProvider()..initialize()),
      ChangeNotifierProvider.value(value: provider),
      ChangeNotifierProvider(create: (_) => VehicleProvider()..initialize()),
      ChangeNotifierProvider(create: (_) => QuotesProvider()..initialize()),
      ChangeNotifierProvider(create: (_) => AuthProvider()),
    ], child: const MecLocApp()));
    await tester.pump();
    expect(find.byType(WorkshopListTile), findsNWidgets(2));
    expect(find.byType(WorkshopPinMarker), findsNWidgets(2));

    await tester.enterText(find.byType(TextField), 'Contag');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(provider.searchQuery, isEmpty);
    expect(find.byType(WorkshopListTile), findsNWidgets(2));
    expect(find.byType(WorkshopPinMarker), findsNWidgets(2));
    expect(find.textContaining('Nenhuma oficina encontrada'), findsNothing);
    expect(find.textContaining('Cadastrar "Contag"'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('sugestões separam locais, oficinas, categorias e CEP', () async {
    final requests = <Uri>[];
    final suggestions = SearchSuggestionService(
        client: MockClient((request) async {
      requests.add(request.url);
      final tags = request.url.queryParametersAll['osm_tag'] ?? const [];
      if (tags.contains('place')) {
        return photon([
          feature(10, 'place', 'city', 'Contagem'),
          feature(11, 'place', 'city', 'Contagem', country: 'PT'),
        ]);
      }
      return photon([
        feature(20, 'shop', 'car_repair', 'Auto Center Contagem',
            city: 'Contagem'),
        feature(21, 'amenity', 'restaurant', 'Restaurante Contagem'),
      ]);
    }));
    final provider = WorkshopProvider(
        openStreetMapService: _Fake(), suggestionService: suggestions);
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);

    await provider.updateSuggestions('Contagem');
    final kinds = provider.suggestions.map((s) => s.kind).toList();
    // O local vem antes das oficinas que apenas têm o termo no nome.
    expect(kinds, [SuggestionKind.place, SuggestionKind.workshop]);
    expect(provider.suggestions.first.title, 'Contagem');
    expect(provider.suggestions.last.workshop!.id, 'osm:node:20');
    expect(requests, hasLength(2));
    expect(requests.every((u) => u.queryParameters['bbox'] != null), isTrue);

    await provider.updateSuggestions('pneu');
    expect(
        provider.suggestions
            .where((s) => s.kind == SuggestionKind.category)
            .single
            .category,
        WorkshopCategory.tireShop);
    // Oficina já conhecida aparece sem depender da rede.
    expect(
        provider.suggestions
            .where((s) => s.kind == SuggestionKind.workshop)
            .map((s) => s.workshop!.id),
        contains('osm:node:2'));

    requests.clear();
    await provider.updateSuggestions('30130-000');
    expect(provider.suggestions.single.kind, SuggestionKind.place);
    expect(provider.suggestions.single.point, isNull);
    expect(requests, isEmpty);
  });

  test('resposta antiga de sugestões não substitui a digitação mais recente',
      () async {
    final slow = Completer<http.Response>();
    final suggestions = SearchSuggestionService(
        client: MockClient((request) async {
      if (request.url.queryParameters['q'] == 'contagem') return slow.future;
      return photon([
        if ((request.url.queryParametersAll['osm_tag'] ?? const [])
            .contains('place'))
          feature(30, 'place', 'city', 'Betim')
      ]);
    }));
    final provider = WorkshopProvider(
        openStreetMapService: _Fake(), suggestionService: suggestions);
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    final first = provider.updateSuggestions('contagem');
    await provider.updateSuggestions('betim');
    slow.complete(photon([feature(10, 'place', 'city', 'Contagem')]));
    await first;
    expect(provider.suggestions.map((s) => s.title), ['Betim']);
  });

  test('resultado remoto com erro de digitação permanece na lista', () async {
    final fake = _Fake()..named = [osm(7, 'Oficina do João')];
    final provider = WorkshopProvider(openStreetMapService: fake);
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);
    await provider.searchWorkshops(query: 'ofcina joao');
    expect(provider.isNameSearch, isTrue);
    expect(provider.getFilteredWorkshops(null).map((w) => w.id),
        contains('osm:node:7'));
    // Uma nova busca de área encerra o modo de resultado por nome.
    await provider.searchWorkshops();
    expect(provider.isNameSearch, isFalse);
  });

  test('categoria digitada não fica fixada na busca seguinte', () async {
    final fake = _Fake();
    final provider = WorkshopProvider(openStreetMapService: fake);
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);
    await provider.searchWorkshops(query: 'pneus');
    expect(provider.selectedCategory, isNull);
    expect(provider.getFilteredWorkshops(null).single.id, 'osm:node:2');
    await provider.searchWorkshops(city: 'Contagem');
    expect(provider.areaLabel, 'Contagem');
    expect(provider.getFilteredWorkshops(null), hasLength(2));
  });

  test('distância parte do usuário quando ele está na região buscada',
      () async {
    final fake = _Fake()
      ..nearby = [
        osm(1, 'Perto do usuário', point: const LatLng(-19.921, -43.94)),
        osm(2, 'Perto do centro do mapa', point: const LatLng(-19.96, -43.94)),
      ];
    final provider = WorkshopProvider(
        openStreetMapService: fake, locationService: _FixedLocation());
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(); // usuário em `center`
    await provider.searchWorkshops(customCenter: const LatLng(-19.96, -43.94));
    expect(provider.distanceFromDevice, isTrue);
    final list = provider.getFilteredWorkshops(null);
    expect(list.first.id, 'osm:node:1');
    expect(list.first.distanceKm, lessThan(0.2));
    // Em outra cidade, a referência volta a ser o centro da área.
    await provider.searchWorkshops(customCenter: const LatLng(-23.55, -46.63));
    expect(provider.distanceFromDevice, isFalse);
  });

  test('voltar ao início restaura a região do usuário e o raio padrão',
      () async {
    const saoPaulo = LatLng(-23.55, -46.63);
    final fake = _Fake()..named = [osm(9, 'Auto Paulista', point: saoPaulo)];
    final provider = WorkshopProvider(
        openStreetMapService: fake, locationService: _FixedLocation());
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops();
    await provider.searchWorkshops(query: 'Auto Paulista');
    expect(provider.getFilteredWorkshops(null).single.id, 'osm:node:9');
    await provider.resetSearch();
    expect(provider.searchQuery, isEmpty);
    expect(provider.isNameSearch, isFalse);
    expect(fake.lastCenter, center);
    expect(fake.lastRadius, isNull);
    expect(provider.getFilteredWorkshops(null).map((w) => w.id),
        ['osm:node:1', 'osm:node:2']);
  });

  test('oficina escolhida na sugestão é exibida mesmo fora da área atual',
      () async {
    final provider = WorkshopProvider(openStreetMapService: _Fake());
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);
    final distant =
        osm(50, 'Garagem Distante', point: const LatLng(-22.9, -43.2));
    provider.focusWorkshop(distant);
    expect(provider.selectedWorkshop?.id, 'osm:node:50');
    expect(provider.getFilteredWorkshops(null).single.id, 'osm:node:50');
    expect(provider.isLoading, isFalse);
  });

  test('lista filtrada é reaproveitada até o estado mudar', () async {
    final provider = WorkshopProvider(openStreetMapService: _Fake());
    addTearDown(provider.dispose);
    await provider.initialize(searchOnStart: false);
    await provider.searchWorkshops(customCenter: center);
    final first = provider.getFilteredWorkshops(null);
    final second = provider.getFilteredWorkshops(null);
    expect(identical(first.first, second.first), isTrue);
    // Quem chama recebe uma cópia: reordenar não corrompe o cache.
    first.clear();
    expect(provider.getFilteredWorkshops(null), hasLength(2));
    provider.setSelectedCategory(WorkshopCategory.tireShop);
    expect(provider.getFilteredWorkshops(null).single.id, 'osm:node:2');
  });

  test('agrupamento só ocorre em conjuntos densos e abaixo do zoom limite', () {
    final few = [for (var i = 0; i < 5; i++) center];
    expect(clusterMarkers(few, pointOf: (p) => p, zoom: 12), hasLength(5));
    final many = [
      for (var i = 0; i < 60; i++)
        LatLng(center.latitude + i * 0.00001, center.longitude),
      const LatLng(-19.5, -43.5),
    ];
    final grouped = clusterMarkers(many, pointOf: (p) => p, zoom: 12);
    expect(grouped.length, lessThan(5));
    expect(grouped.fold<int>(0, (sum, c) => sum + c.items.length), 61);
    expect(grouped.any((c) => c.isSingle), isTrue);
    expect(clusterMarkers(many, pointOf: (p) => p, zoom: 17), hasLength(61));
  });

  test('erros técnicos viram mensagens amigáveis', () {
    expect(friendlyErrorMessage(TimeoutException('x')), contains('demorou'));
    expect(
        friendlyErrorMessage(
            http.ClientException('Failed host lookup: overpass-api.de')),
        contains('Sem conexão'));
    expect(friendlyErrorMessage(const FormatException('bad')),
        contains('inesperada'));
    expect(friendlyErrorMessage(Exception('Local não encontrado.')),
        'Local não encontrado.');
    expect(friendlyErrorMessage(StateError('interno')),
        isNot(contains('interno')));
  });
}
