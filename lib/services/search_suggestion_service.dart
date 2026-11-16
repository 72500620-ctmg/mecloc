import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../models/search_suggestion.dart';
import '../models/workshop.dart';
import 'workshop_discovery_service.dart';

/// Sugestões remotas (locais e oficinas) para o campo de busca.
///
/// Usa o Photon, que tolera acentos ausentes e erros de digitação. Falhas de
/// rede resultam em lista vazia: sugestões nunca interrompem a digitação.
class SearchSuggestionService {
  SearchSuggestionService(
      {http.Client? client,
      this.headers = const {},
      this.timeout = const Duration(seconds: 4)})
      : _client = client ?? http.Client();

  final http.Client _client;
  final Map<String, String> headers;
  final Duration timeout;

  static const _host = 'photon.komoot.io';
  // Oeste, sul, leste, norte do território brasileiro.
  static const _brazilBox = '-74.0,-34.0,-34.0,5.3';
  static const _distance = Distance(roundResult: false);

  static bool isCep(String text) =>
      RegExp(r'^\d{5}-?\d{3}$').hasMatch(text.trim());

  Future<List<SearchSuggestion>> places(String text, {LatLng? near}) async {
    final features = await _query(text, near, tags: const ['place'], limit: 5);
    final seen = <String>{};
    final result = <SearchSuggestion>[];
    for (final feature in features) {
      final props = feature['properties'] as Map<String, dynamic>? ?? {};
      final point = _point(feature);
      final name = props['name']?.toString().trim() ?? '';
      if (point == null || name.isEmpty) continue;
      final region = [
        if (props['city'] != null && props['city'] != name) props['city'],
        props['state'],
      ].whereType<String>().where((part) => part.isNotEmpty).join(' · ');
      if (!seen.add('$name|$region')) continue;
      result.add(SearchSuggestion.place(
          title: name,
          subtitle: [_placeKind(props['osm_value']?.toString()), region]
              .where((part) => part.isNotEmpty)
              .join(' · '),
          point: point));
    }
    return result;
  }

  Future<List<SearchSuggestion>> workshops(String text, {LatLng? near}) async {
    final features = await _query(text, near,
        tags: WorkshopDiscoveryService.photonTags, limit: 6);
    final result = <SearchSuggestion>[];
    for (final feature in features) {
      Workshop? w;
      try {
        w = WorkshopDiscoveryService.workshopFromPhoton(feature,
            brazilOnly: true);
      } on TypeError {
        continue;
      }
      if (w == null ||
          w.latitude == null ||
          w.longitude == null ||
          w.isExcludedFromDiscovery) {
        continue;
      }
      final km = near == null
          ? null
          : _distance.as(LengthUnit.Kilometer, near,
              LatLng(w.latitude!, w.longitude!));
      final props = feature['properties'] as Map<String, dynamic>? ?? {};
      result.add(SearchSuggestion.workshop(
          km == null ? w : w.copyWith(distanceKm: km),
          title: w.name,
          subtitle: [
            w.categoryType.label,
            props['city'] ?? props['state'],
            if (km != null)
              km < 1 ? '${(km * 1000).round()} m' : '${km.toStringAsFixed(1)} km',
          ].whereType<String>().where((part) => part.isNotEmpty).join(' · ')));
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> _query(String text, LatLng? near,
      {required List<String> tags, required int limit}) async {
    final term = text.trim();
    if (term.length < 3) return const [];
    try {
      final uri = Uri.https(_host, '/api/', <String, dynamic>{
        'q': term,
        'limit': '$limit',
        'lang': 'default',
        'osm_tag': tags,
        'bbox': _brazilBox,
        if (near != null) 'lat': '${near.latitude}',
        if (near != null) 'lon': '${near.longitude}',
      });
      final response = await _client.get(uri, headers: headers).timeout(timeout);
      if (response.statusCode != 200) return const [];
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) return const [];
      return (decoded['features'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .where((feature) {
        final country = (feature['properties']
                as Map<String, dynamic>?)?['countrycode']
            ?.toString()
            .toUpperCase();
        return country == null || country == 'BR';
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  static LatLng? _point(Map<String, dynamic> feature) {
    final coords =
        (feature['geometry'] as Map<String, dynamic>?)?['coordinates'];
    if (coords is! List ||
        coords.length < 2 ||
        coords[0] is! num ||
        coords[1] is! num) {
      return null;
    }
    return LatLng((coords[1] as num).toDouble(), (coords[0] as num).toDouble());
  }

  static String _placeKind(String? value) => switch (value) {
        'city' || 'town' || 'municipality' => 'Cidade',
        'village' || 'hamlet' => 'Povoado',
        'suburb' || 'neighbourhood' || 'quarter' || 'borough' => 'Bairro',
        'state' => 'Estado',
        _ => 'Local',
      };

  void dispose() => _client.close();
}
