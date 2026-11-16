import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/search_suggestion.dart';
import '../models/vehicle.dart';
import '../models/workshop.dart';
import '../models/workshop_search_result.dart';
import '../utils/friendly_error.dart';
import '../utils/opening_hours.dart';
import '../utils/search_text.dart';
import '../services/location_service.dart';
import '../services/open_street_map_service.dart';
import '../services/search_suggestion_service.dart';
import '../services/workshop_discovery_service.dart';

/// O servidor recusou uma gravação; a mensagem pode ser exibida à pessoa.
class WorkshopSyncException implements Exception {
  const WorkshopSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

class WorkshopProvider extends ChangeNotifier {
  WorkshopProvider({
    OpenStreetMapService? openStreetMapService,
    LocationService? locationService,
    SearchSuggestionService? suggestionService,
    List<Workshop> demoWorkshops = const [],
  })  : _openStreetMapService = openStreetMapService ?? OpenStreetMapService(),
        _locationService = locationService ?? LocationService(),
        _suggestionService = suggestionService,
        _demoWorkshops = demoWorkshops;

  static const _favoritesKey = 'favorite_workshop_ids';
  static const _favoriteDataKey = 'favorite_workshop_data';
  static const _recentSearchesKey = 'recent_search_terms';
  static const _customWorkshopsKey = 'custom_registered_workshops_v1';
  static const _reviewsKey = 'workshop_reviews_cache_v1';
  static const _lastKnownLatKey = 'last_known_device_lat';
  static const _lastKnownLngKey = 'last_known_device_lng';

  final Map<String, List<WorkshopReview>> _reviewsByWorkshop = {};

  final OpenStreetMapService _openStreetMapService;
  final LocationService _locationService;
  SearchSuggestionService? _suggestionService;
  final List<Workshop> _demoWorkshops;

  /// Cadastros do app somados às oficinas de demonstração injetadas.
  List<Workshop> get _knownCustom => [
        for (final demo in _demoWorkshops)
          if (!_customWorkshops.any((w) => w.id == demo.id)) demo,
        ..._customWorkshops,
      ];

  // Busca por nome: os resultados remotos já foram casados pelo servidor com
  // tolerância a acentos e erros, e não passam de novo pelo filtro literal.
  Set<String>? _nameResultIds;
  String? _areaLabel;

  // Sugestões exibidas durante a digitação.
  List<SearchSuggestion> _suggestions = const [];
  int _suggestionGeneration = 0;
  bool _suggestionsLoading = false;

  // Cache da lista filtrada: recalculada apenas quando o estado muda.
  int _revision = 0;
  int _filteredRevision = -1;
  Vehicle? _filteredVehicle;
  List<Workshop> _filtered = const [];

  @override
  void notifyListeners() {
    _revision++;
    if (_disposed) return;
    super.notifyListeners();
  }

  List<Workshop> _workshops = [];
  List<Workshop> _customWorkshops = [];
  final Map<String, Workshop> _savedWorkshops = {};
  int _searchGeneration = 0;
  String? _pendingSearch;
  bool _disposed = false;
  Set<String> _favoriteIds = {};
  List<String> _recentSearches = [];
  bool _isLoading = false;
  String? _errorMessage;
  String? _searchNotice;
  bool _resultsStale = false;
  DateTime? _automaticRetryAt;
  bool _lastSearchAutomatic = false;
  Future<void> Function()? _retryAction;
  int _activeRadiusMeters = 8000;
  ({double south, double west, double north, double east})? _activeBounds;
  bool _hasSearched = false;
  LatLng? _searchCenter;
  LatLng? _deviceLocation;

  String _searchQuery = '';
  WorkshopCategory? _selectedCategory;
  Workshop? _selectedWorkshop;
  bool _onlyCompatibleWithVehicle = false;
  bool _onlyOpenNow = false;

  List<Workshop> get workshops => List.unmodifiable(_workshops);
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  String? get searchNotice => _searchNotice;
  bool get resultsStale => _resultsStale;
  DateTime? get automaticRetryAt => _automaticRetryAt;
  bool get lastSearchAutomatic => _lastSearchAutomatic;
  void cancelAutomaticSearch() {
    if (!_isLoading || !_lastSearchAutomatic) return;
    _searchGeneration++;
    _openStreetMapService.cancelDiscoverySearches();
    _isLoading = false;
    _pendingSearch = null;
    notifyListeners();
  }

  bool get hasSearched => _hasSearched;
  LatLng? get searchCenter => _searchCenter;
  LatLng? get deviceLocation => _deviceLocation;
  Set<String> get favoriteIds => _favoriteIds;
  List<String> get recentSearches => List.unmodifiable(_recentSearches);

  String get searchQuery => _searchQuery;

  /// Verdadeiro quando a lista mostra o resultado de uma busca por nome.
  bool get isNameSearch => _nameResultIds != null;

  /// Local escolhido pela pessoa (cidade, bairro ou CEP), quando houver.
  String? get areaLabel => _areaLabel;
  List<SearchSuggestion> get suggestions => _suggestions;
  bool get suggestionsLoading => _suggestionsLoading;

  /// A distância exibida parte do usuário quando ele está na região buscada;
  /// caso contrário, do centro da área (ex.: busca em outra cidade).
  LatLng? get distanceReference {
    final center = _searchCenter, device = _deviceLocation;
    if (device == null) return center;
    if (center == null) return device;
    return const Distance(roundResult: false)
                .as(LengthUnit.Kilometer, device, center) <=
            50
        ? device
        : center;
  }

  bool get distanceFromDevice =>
      _deviceLocation != null && distanceReference == _deviceLocation;
  WorkshopCategory? get selectedCategory => _selectedCategory;
  Workshop? get selectedWorkshop => _selectedWorkshop;
  bool get onlyCompatibleWithVehicle => _onlyCompatibleWithVehicle;
  bool get onlyOpenNow => _onlyOpenNow;

  List<Workshop> get favoriteWorkshops {
    final list = <Workshop>[];
    for (final id in _favoriteIds) {
      final w = _savedWorkshops[id] ??
          _knownCustom.where((cw) => cw.id == id).firstOrNull ??
          _workshops.where((osm) => osm.id == id).firstOrNull;
      if (w != null) {
        list.add(w);
      }
    }
    return list;
  }

  List<Workshop> get customWorkshops => List.unmodifiable(_customWorkshops);

  bool isFavorite(String id) => _favoriteIds.contains(id);

  Future<void> initialize({bool searchOnStart = true}) async {
    final preferences = await SharedPreferences.getInstance();
    _favoriteIds = preferences.getStringList(_favoritesKey)?.toSet() ?? {};
    _recentSearches = preferences.getStringList(_recentSearchesKey) ?? [];
    for (final raw
        in preferences.getStringList(_favoriteDataKey) ?? <String>[]) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        Workshop? workshop;
        if (data.containsKey('tags')) {
          workshop = Workshop.fromOverpassJson(data);
        } else {
          workshop = Workshop.fromJson(data);
        }
        if (_favoriteIds.contains(workshop.id)) {
          _savedWorkshops[workshop.id] = workshop;
        }
      } catch (_) {/* Ignore an invalid saved entry. */}
    }

    final customRaw =
        preferences.getStringList(_customWorkshopsKey) ?? <String>[];
    _customWorkshops = [];
    for (final raw in customRaw) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        _customWorkshops.add(Workshop.fromJson(data));
      } catch (_) {/* Ignore an invalid entry. */}
    }

    final reviewsRaw = preferences.getString(_reviewsKey);
    if (reviewsRaw != null) {
      try {
        final decoded = jsonDecode(reviewsRaw) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final listJson = entry.value as List<dynamic>;
          _reviewsByWorkshop[entry.key] = listJson
              .map((j) => WorkshopReview.fromJson(j as Map<String, dynamic>))
              .toList();
        }
      } catch (_) {/* Ignore corrupted reviews cache */}
    }

    // Garante que oficinas favoritas customizadas ou parceiras estejam disponíveis
    for (final id in _favoriteIds) {
      if (!_savedWorkshops.containsKey(id)) {
        final match = _knownCustom.where((w) => w.id == id).firstOrNull;
        if (match != null) {
          _savedWorkshops[id] = match;
        }
      }
    }

    // Carrega instantaneamente a última localização conhecida do usuário (elimina o salto de Brasília)
    final savedLat = preferences.getDouble(_lastKnownLatKey);
    final savedLng = preferences.getDouble(_lastKnownLngKey);
    if (savedLat != null && savedLng != null) {
      _deviceLocation = LatLng(savedLat, savedLng);
      _searchCenter = _deviceLocation;
      _openStreetMapService.proximityCenter = _deviceLocation;
    }

    if (!_disposed) notifyListeners();
    unawaited(_syncCloudWorkshops());
    if (searchOnStart && !_disposed && !_hasSearched) {
      await searchWorkshops();
    }
  }

  LatLng? _lastCloudSyncCenter;

  /// Sincroniza os cadastros da nuvem apenas na faixa ao redor de [center]
  /// (~70 km), em vez de baixar a coleção inteira a cada abertura do app.
  Future<void> _syncCloudWorkshops([LatLng? center]) async {
    final around = center ?? _searchCenter ?? _deviceLocation;
    if (around == null) return;
    final last = _lastCloudSyncCenter;
    if (last != null &&
        const Distance(roundResult: false)
                .as(LengthUnit.Kilometer, last, around) <
            25) {
      return;
    }
    _lastCloudSyncCenter = around;
    const latDelta = 0.65;
    final lonDelta =
        latDelta / math.max(0.2, math.cos(around.latitude * math.pi / 180));
    bool inBand(Workshop w) =>
        w.latitude != null &&
        w.longitude != null &&
        (w.latitude! - around.latitude).abs() <= latDelta &&
        (w.longitude! - around.longitude).abs() <= lonDelta;
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('workshops')
          .where('latitude', isGreaterThanOrEqualTo: around.latitude - latDelta)
          .where('latitude', isLessThanOrEqualTo: around.latitude + latDelta)
          .limit(300)
          .get()
          .timeout(const Duration(seconds: 8));
      if (_disposed) return;
      final cloud = <String, Workshop>{};
      for (final doc in snapshot.docs) {
        try {
          final w = Workshop.fromJson({...doc.data(), 'id': doc.id});
          if (inBand(w)) cloud[w.id] = w;
        } catch (_) {/* Ignora somente o cadastro inválido. */}
      }
      // Na faixa consultada a nuvem é a fonte de verdade; fora dela, os
      // cadastros já conhecidos (ex.: os do próprio usuário) são mantidos.
      _customWorkshops = [
        ...cloud.values,
        ..._customWorkshops
            .where((w) => !cloud.containsKey(w.id) && !inBand(w)),
      ];
      notifyListeners();
      final preferences = await SharedPreferences.getInstance();
      if (_disposed) return;
      await preferences.setStringList(_customWorkshopsKey,
          _customWorkshops.map((w) => jsonEncode(w.toJson())).toList());
    } catch (error) {
      _lastCloudSyncCenter = last;
      debugPrint('Firestore fetch workshops fallback: $error');
    }
  }

  Future<void> searchWorkshops({
    String city = '',
    String query = '',
    LatLng? customCenter,
    int? radiusMeters,
    ({double south, double west, double north, double east})? boundingBox,
    bool automatic = false,
    bool forceRefresh = false,
  }) async {
    final term = (query.isNotEmpty ? query : city).trim();
    final key = '$term|$customCenter|$radiusMeters|$boundingBox';
    if (_isLoading && _pendingSearch == key) return;
    _retryAction = () => searchWorkshops(
        city: city,
        query: query,
        customCenter: customCenter,
        radiusMeters: radiusMeters,
        boundingBox: boundingBox,
        forceRefresh: true);
    final generation = ++_searchGeneration;
    _lastSearchAutomatic = automatic;
    _openStreetMapService.cancelDiscoverySearches();
    _pendingSearch = key;
    _isLoading = true;
    _errorMessage = null;
    _searchNotice = null;
    _automaticRetryAt = null;
    _hasSearched = true;
    _selectedWorkshop = null;
    _nameResultIds = null;
    if (term.isNotEmpty) {
      _searchQuery = term;
      _areaLabel = null;
      unawaited(addRecentSearch(term));
    } else if (customCenter == null) {
      _searchQuery = '';
      _areaLabel = null;
    }
    notifyListeners();
    bool stale() => _disposed || generation != _searchGeneration;
    Future<List<Workshop>> nearby(LatLng center,
            {int? radius,
            ({
              double south,
              double west,
              double north,
              double east
            })? bounds}) =>
        _openStreetMapService.searchNearbyWorkshops(center,
            radiusMeters: radius,
            boundingBox: bounds,
            automatic: automatic,
            forceRefresh: forceRefresh, onProgress: (items) {
          if (!stale()) {
            _acceptResults(items);
            notifyListeners();
          }
        });
    try {
      if (customCenter != null) {
        _setSearchArea(customCenter,
            radius: radiusMeters ?? 8000, bounds: boundingBox);
        final results = await nearby(customCenter,
            radius: radiusMeters, bounds: boundingBox);
        if (!stale()) _acceptResults(results);
        return;
      }
      if (city.trim().isNotEmpty) {
        final center = await _openStreetMapService.geocodeCity(city.trim());
        if (stale()) return;
        _searchQuery = ''; // A cidade define a área, não um filtro de endereço.
        _areaLabel = city.trim();
        _setSearchArea(center);
        final results = await nearby(center);
        if (!stale()) _acceptResults(results);
        return;
      }
      if (term.isEmpty) {
        final center = await _locationService.getCurrentLocation();
        if (stale()) return;
        _deviceLocation = center;
        _setSearchArea(center);
        final preferences = await SharedPreferences.getInstance();
        if (stale()) return;
        await preferences.setDouble(_lastKnownLatKey, center.latitude);
        await preferences.setDouble(_lastKnownLngKey, center.longitude);
        if (stale()) return;
        final results = await nearby(center);
        if (!stale()) _acceptResults(results);
        return;
      }
      final category = Workshop.categoryForSearch(term);
      final localMatches = getFilteredWorkshops(null);
      final localPoint = localMatches
          .where((w) => w.latitude != null && w.longitude != null)
          .firstOrNull;
      final reference = _searchCenter ??
          _deviceLocation ??
          (localPoint == null
              ? null
              : LatLng(localPoint.latitude!, localPoint.longitude!));
      if (category != null) {
        // O próprio termo filtra por categoria (ver getFilteredWorkshops);
        // nada fica "grudado" para as buscas seguintes.
        final center = reference ?? await _locationService.getCurrentLocation();
        if (stale()) return;
        _setSearchArea(center);
        final results = await nearby(center);
        if (!stale()) _acceptResults(results);
        return;
      }
      // Oficinas cadastradas no app respondem pelo nome em qualquer região,
      // não só na área que o mapa já exibiu.
      final knownMatches = {
        for (final w in [
          ...localMatches,
          ..._knownCustom.where((w) =>
              !w.isExcludedFromDiscovery &&
              w.latitude != null &&
              w.longitude != null &&
              _matchesText(w, term)),
        ])
          w.id: w
      }.values.toList();
      Object? nameFailure;
      var nameSearchAnswered = false;
      if (reference != null) {
        try {
          final results = await _openStreetMapService.searchWorkshopsByName(
              term, reference);
          if (stale()) return;
          nameSearchAnswered = true;
          // A consulta remota foi executada mesmo quando já havia correspondência local.
          if (results.isNotEmpty || knownMatches.isNotEmpty) {
            _showNameResults(reference, results, knownMatches);
            return;
          }
        } on DiscoveryCancelled {
          rethrow;
        } catch (error) {
          nameFailure = error;
          if (stale()) return;
          if (knownMatches.isNotEmpty) {
            _showNameResults(reference, const [], knownMatches);
            return;
          }
        }
      }
      LatLng center;
      if (stale()) return;
      try {
        _openStreetMapService.proximityCenter = reference;
        center = await _openStreetMapService.geocodeCity(term);
      } catch (error) {
        if (stale()) return;
        // O nome foi consultado com sucesso e o termo também não é um local:
        // a busca terminou sem correspondências, o que não é um erro.
        if (nameSearchAnswered && reference != null) {
          _setSearchArea(reference, radius: 35000);
          _workshops = [];
          _searchNotice = null;
          _resultsStale = false;
          _selectedWorkshop = null;
          return;
        }
        throw nameFailure ?? error;
      }
      if (stale()) return;
      _searchQuery = '';
      _areaLabel = term;
      _setSearchArea(center);
      final results = await nearby(center);
      if (!stale()) _acceptResults(results);
    } on AutomaticSearchDeferred catch (deferred) {
      if (!stale()) _automaticRetryAt = deferred.until;
    } on DiscoveryCancelled {
      // Uma busca mais recente assumiu o controle da tela.
    } catch (error) {
      if (!stale()) {
        _errorMessage = friendlyErrorMessage(error);
      }
    } finally {
      if (!stale()) {
        _isLoading = false;
        _pendingSearch = null;
        notifyListeners();
      }
    }
  }

  /// Exibe o resultado da busca por nome. A área ativa é ampliada até a
  /// correspondência mais distante; caso contrário, oficinas encontradas fora
  /// da região já exibida no mapa seriam descartadas pelo filtro de área.
  void _showNameResults(
      LatLng reference, List<Workshop> remote, List<Workshop> known) {
    const distance = Distance(roundResult: false);
    var radius = 35000.0;
    for (final w in [...remote, ...known]) {
      if (w.latitude == null || w.longitude == null) continue;
      radius = math.max(
          radius,
          distance.as(LengthUnit.Meter, reference,
                  LatLng(w.latitude!, w.longitude!)) +
              500);
    }
    _setSearchArea(reference, radius: radius.ceil());
    _nameResultIds = {for (final w in remote) w.id};
    _acceptResults(remote.isNotEmpty ? remote : known);
    _selectedWorkshop = getFilteredWorkshops(null).firstOrNull;
  }

  void _setSearchArea(LatLng center,
      {int radius = 8000,
      ({double south, double west, double north, double east})? bounds}) {
    _searchCenter = center;
    unawaited(_syncCloudWorkshops(center));
    _activeRadiusMeters = radius;
    _activeBounds = bounds;
    _openStreetMapService.proximityCenter = center;
    notifyListeners();
  }

  void _acceptResults(List<Workshop> results) {
    _revision++;
    _searchNotice = results is WorkshopSearchResult ? results.notice : null;
    _resultsStale = results is WorkshopSearchResult && results.isStale;
    _workshops = {
      if (results is WorkshopSearchResult &&
          (!results.isComplete || results.isStale))
        for (final w in _workshops)
          if (!w.isExcludedFromDiscovery && _withinCurrentArea(w)) w.id: w,
      for (final w in results)
        if (!w.isExcludedFromDiscovery) w.id: w
    }.values.toList();
    _sortByDistance(_workshops);
    // Preserva a recuperação de coordenadas de cadastros antigos sem posição.
    var changed = false;
    for (var i = 0; i < _customWorkshops.length; i++) {
      final custom = _customWorkshops[i];
      if (custom.latitude != null && custom.longitude != null) continue;
      final match = _workshops
          .where((w) =>
              w.latitude != null &&
              w.longitude != null &&
              normalizeSearchText(w.name) == normalizeSearchText(custom.name))
          .firstOrNull;
      if (match != null) {
        _customWorkshops[i] = custom.copyWith(
            latitude: match.latitude, longitude: match.longitude);
        changed = true;
      }
    }
    if (changed) unawaited(_persistCustomCoordinates());
  }

  Future<void> _persistCustomCoordinates() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(_customWorkshopsKey,
        _customWorkshops.map((w) => jsonEncode(w.toJson())).toList());
  }

  Future<void> retrySearch() {
    return _retryAction?.call() ?? searchWorkshops();
  }

  void _sortByDistance(List<Workshop> list) {
    final center = distanceReference;
    if (center == null) return;
    for (var i = 0; i < list.length; i++) {
      final w = list[i];
      if (w.latitude != null && w.longitude != null) {
        list[i] = w.copyWith(
            distanceKm: const Distance(roundResult: false).as(
                LengthUnit.Kilometer,
                center,
                LatLng(w.latitude!, w.longitude!)));
      }
    }
    list.sort((a, b) => (a.distanceKm ?? double.infinity)
        .compareTo(b.distanceKm ?? double.infinity));
  }

  /// Filtra a lista já carregada por texto (nome, endereço, serviço).
  void setSearchQuery(String query) {
    _searchQuery = query;
    _nameResultIds = null;
    notifyListeners();
  }

  /// Volta ao estado inicial: sem filtros, na região do usuário (ou na última
  /// área do mapa) e com o raio padrão.
  Future<void> resetSearch() async {
    _searchQuery = '';
    _selectedCategory = null;
    _nameResultIds = null;
    _areaLabel = null;
    _onlyCompatibleWithVehicle = false;
    _onlyOpenNow = false;
    final target = _deviceLocation ?? _searchCenter;
    if (target == null) {
      notifyListeners();
      return;
    }
    await searchWorkshops(customCenter: target);
  }

  /// Busca oficinas ao redor de um local escolhido explicitamente.
  Future<void> searchAt(LatLng point, {String? label}) async {
    _searchQuery = '';
    _areaLabel = label;
    await searchWorkshops(customCenter: point);
  }

  /// Exibe uma oficina escolhida nas sugestões, mesmo fora da área atual.
  void focusWorkshop(Workshop workshop) {
    if (workshop.latitude == null || workshop.longitude == null) return;
    _searchGeneration++;
    _openStreetMapService.cancelDiscoverySearches();
    _isLoading = false;
    _pendingSearch = null;
    _errorMessage = null;
    _hasSearched = true;
    _areaLabel = null;
    _searchQuery = workshop.name;
    _setSearchArea(LatLng(workshop.latitude!, workshop.longitude!));
    _nameResultIds = {workshop.id};
    _acceptResults(WorkshopSearchResult([workshop], isComplete: false));
    _searchNotice = null;
    _selectedWorkshop = getFilteredWorkshops(null)
            .where((w) => w.id == workshop.id)
            .firstOrNull ??
        workshop;
    unawaited(addRecentSearch(workshop.name));
    notifyListeners();
  }

  /// Atualiza as sugestões para o texto digitado. As locais (recentes,
  /// categorias e oficinas conhecidas) aparecem na hora; as remotas chegam
  /// depois e são descartadas se a pessoa já digitou outra coisa.
  Future<void> updateSuggestions(String text) async {
    final generation = ++_suggestionGeneration;
    final term = text.trim();
    final q = normalizeSearchText(term);
    final local = <SearchSuggestion>[];
    if (q.isEmpty) {
      local.addAll(_recentSearches.take(6).map(SearchSuggestion.recent));
    } else {
      if (SearchSuggestionService.isCep(term)) {
        local.add(SearchSuggestion.place(
            title: term, subtitle: 'CEP · buscar oficinas neste endereço'));
      }
      final byQuery = Workshop.categoryForSearch(term);
      for (final category in WorkshopCategory.values) {
        if (category == byQuery ||
            (q.length >= 3 &&
                normalizeSearchText(category.label).contains(q))) {
          local.add(SearchSuggestion.category(category,
              title: '${category.label} perto de você'));
        }
      }
      if (q.length >= 2) {
        final seen = <String>{};
        for (final w in [
          ..._knownCustom,
          ..._savedWorkshops.values,
          ..._workshops
        ]) {
          if (seen.length >= 4) break;
          if (w.isExcludedFromDiscovery ||
              w.latitude == null ||
              w.longitude == null ||
              !normalizeSearchText(w.name).contains(q) ||
              !seen.add(w.id)) {
            continue;
          }
          local.add(SearchSuggestion.workshop(w,
              title: w.name,
              subtitle: [w.categoryType.label, w.address]
                  .where((part) => part.isNotEmpty)
                  .join(' · ')));
        }
      }
      local.addAll(_recentSearches
          .where((recent) =>
              normalizeSearchText(recent).contains(q) &&
              normalizeSearchText(recent) != q)
          .take(2)
          .map(SearchSuggestion.recent));
    }
    _suggestions = local;
    final remote = q.length >= 3 && !SearchSuggestionService.isCep(term);
    _suggestionsLoading = remote;
    notifyListeners();
    if (!remote) return;
    final service = _suggestionService ??= SearchSuggestionService();
    final near = _deviceLocation ?? _searchCenter;
    final results = await Future.wait([
      service.places(term, near: near),
      service.workshops(term, near: near),
    ]);
    if (_disposed || generation != _suggestionGeneration) return;
    final knownIds = {
      for (final s in local)
        if (s.workshop != null) s.workshop!.id
    };
    _suggestions = [
      ...local.where((s) => s.kind != SuggestionKind.recent),
      ...results[0],
      ...results[1].where((s) => !knownIds.contains(s.workshop!.id)),
      ...local.where((s) => s.kind == SuggestionKind.recent),
    ];
    _suggestionsLoading = false;
    notifyListeners();
  }

  void clearSuggestions() {
    _suggestionGeneration++;
    if (_suggestions.isEmpty && !_suggestionsLoading) return;
    _suggestions = const [];
    _suggestionsLoading = false;
    notifyListeners();
  }

  void setSelectedCategory(WorkshopCategory? category) {
    if (_selectedCategory == category) {
      _selectedCategory = null;
    } else {
      _selectedCategory = category;
    }
    notifyListeners();
  }

  void setSelectedWorkshop(Workshop? workshop) {
    _selectedWorkshop = workshop;
    notifyListeners();
  }

  void selectWorkshop(Workshop? workshop) => setSelectedWorkshop(workshop);

  /// Mantém apenas oficinas com horário conhecido e abertas neste momento.
  void toggleOnlyOpenNow() {
    _onlyOpenNow = !_onlyOpenNow;
    notifyListeners();
  }

  void toggleOnlyCompatible() {
    _onlyCompatibleWithVehicle = !_onlyCompatibleWithVehicle;
    notifyListeners();
  }

  Future<void> addRecentSearch(String term) async {
    final trimmed = term.trim();
    if (trimmed.isEmpty) return;

    _recentSearches.remove(trimmed);
    _recentSearches.insert(0, trimmed);
    if (_recentSearches.length > 8) {
      _recentSearches = _recentSearches.sublist(0, 8);
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(_recentSearchesKey, _recentSearches);
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> clearRecentSearches() async {
    _recentSearches.clear();
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_recentSearchesKey);
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> toggleFavorite(String workshopId, [Workshop? workshop]) async {
    if (_favoriteIds.remove(workshopId)) {
      _savedWorkshops.remove(workshopId);
    } else {
      final found = workshop ??
          _savedWorkshops[workshopId] ??
          _knownCustom.where((w) => w.id == workshopId).firstOrNull ??
          _workshops.where((w) => w.id == workshopId).firstOrNull ??
          (_selectedWorkshop?.id == workshopId ? _selectedWorkshop : null);

      if (found == null) return;
      _favoriteIds.add(workshopId);
      _savedWorkshops[workshopId] = found;
    }
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(_favoritesKey, _favoriteIds.toList());
    await preferences.setStringList(
      _favoriteDataKey,
      _savedWorkshops.values.map((w) => jsonEncode(w.toJson())).toList(),
    );
  }

  /// Converte um endereço em coordenadas; `null` quando não foi localizado.
  Future<LatLng?> geocodeAddress(String address) async {
    try {
      return await _openStreetMapService.geocodeCity(address);
    } catch (_) {
      return null;
    }
  }

  /// Salva o cadastro no aparelho e, havendo dono, na nuvem.
  ///
  /// Devolve `true` quando a nuvem confirmou a gravação e `false` quando ela
  /// ficou pendente (sem conexão ou cadastro local sem dono). Se o servidor
  /// recusar, o cadastro local é desfeito e [WorkshopSyncException] é lançada:
  /// a tela nunca mostra sucesso para algo que não foi salvo.
  Future<bool> registerCustomWorkshop(Workshop workshop) async {
    final previous = List<Workshop>.of(_customWorkshops);
    _customWorkshops.removeWhere((w) => w.id == workshop.id);
    _customWorkshops.insert(0, workshop);
    await _persistCustomCoordinates();
    if (!_disposed) notifyListeners();
    if (workshop.ownerId == null) return false;

    try {
      await FirebaseFirestore.instance
          .collection('workshops')
          .doc(workshop.id)
          .set(workshop.toFirestore(), SetOptions(merge: true))
          .timeout(const Duration(seconds: 10));
      return true;
    } on TimeoutException {
      // Sem resposta: o SDK mantém a gravação na fila e envia ao reconectar.
      return false;
    } on FirebaseException catch (e) {
      debugPrint('Firestore register workshop error: $e');
      if (e.code == 'unavailable' || e.code == 'no-app') return false;
      _customWorkshops = previous;
      await _persistCustomCoordinates();
      if (!_disposed) notifyListeners();
      throw WorkshopSyncException(e.code == 'permission-denied'
          ? 'O servidor recusou o cadastro. Confira os dados e se você está conectado à sua conta.'
          : 'Não foi possível salvar a oficina agora. Tente novamente.');
    } catch (e) {
      debugPrint('Firestore register workshop error: $e');
      return false;
    }
  }

  Future<void> removeCustomWorkshop(String workshopId) async {
    _customWorkshops.removeWhere((w) => w.id == workshopId);
    await _persistCustomCoordinates();
    if (!_disposed) notifyListeners();

    try {
      await FirebaseFirestore.instance
          .collection('workshops')
          .doc(workshopId)
          .delete();
    } catch (e) {
      debugPrint('Firestore delete workshop error: $e');
    }
  }

  List<WorkshopReview> getReviewsForWorkshop(String workshopId) {
    return _reviewsByWorkshop[workshopId] ?? const [];
  }

  static CollectionReference<Map<String, dynamic>> _reviewsOf(
          String workshopId) =>
      FirebaseFirestore.instance
          .collection('workshop_reviews')
          .doc(workshopId)
          .collection('reviews');

  /// Publica a avaliação. Com autor identificado, ela é gravada na nuvem em
  /// `workshop_reviews/{oficina}/reviews/{uid}` (uma por pessoa) antes de
  /// aparecer; se o servidor recusar, [WorkshopSyncException] é lançada.
  /// A média é sempre calculada a partir das avaliações lidas, nunca gravada
  /// pelo cliente no cadastro da oficina.
  Future<void> addReview({
    required String workshopId,
    required WorkshopReview review,
  }) async {
    final authorId = review.authorId;
    if (authorId != null) {
      try {
        await _reviewsOf(workshopId).doc(authorId).set({
          ...review.toJson(),
          'createdAt': FieldValue.serverTimestamp(),
        }).timeout(const Duration(seconds: 10));
      } on TimeoutException {
        // Fica na fila do SDK e é enviada ao reconectar.
      } on FirebaseException catch (e) {
        debugPrint('Firestore addReview: $e');
        if (e.code != 'unavailable' && e.code != 'no-app') {
          throw WorkshopSyncException(e.code == 'permission-denied'
              ? 'Não foi possível publicar: entre na sua conta e tente novamente.'
              : 'Não foi possível publicar a avaliação agora. Tente novamente.');
        }
      } catch (e) {
        debugPrint('Firestore addReview: $e');
      }
    }
    final list = [
      review,
      // Uma avaliação por pessoa: a nova substitui a anterior do mesmo autor.
      ...(_reviewsByWorkshop[workshopId] ?? const <WorkshopReview>[])
          .where((r) => authorId == null || r.authorId != authorId),
    ];
    await _storeReviews(workshopId, list);
  }

  /// Carrega da nuvem as avaliações mais recentes da oficina.
  Future<void> loadReviews(String workshopId) async {
    try {
      final snapshot = await _reviewsOf(workshopId)
          .orderBy('createdAt', descending: true)
          .limit(50)
          .get()
          .timeout(const Duration(seconds: 8));
      if (_disposed) return;
      final cloud = <WorkshopReview>[];
      for (final doc in snapshot.docs) {
        try {
          cloud.add(WorkshopReview.fromJson(
              {...doc.data(), 'authorId': doc.id}));
        } catch (_) {/* Ignora somente a avaliação inválida. */}
      }
      final cloudAuthors = {for (final r in cloud) r.authorId};
      await _storeReviews(workshopId, [
        // Avaliações locais sem autor (legado) ou ainda na fila de envio.
        ...(_reviewsByWorkshop[workshopId] ?? const <WorkshopReview>[])
            .where((r) => !cloudAuthors.contains(r.authorId)),
        ...cloud,
      ]);
    } catch (e) {
      debugPrint('Firestore loadReviews: $e');
    }
  }

  Future<void> _storeReviews(
      String workshopId, List<WorkshopReview> list) async {
    _reviewsByWorkshop[workshopId] = list;
    final ratingCount = list.length;
    final avgRating = list.isEmpty
        ? null
        : double.parse((list.fold<double>(0, (acc, r) => acc + r.rating) /
                list.length)
            .toStringAsFixed(1));
    Workshop rated(Workshop w) => w.copyWith(
        reviews: list, rating: avgRating, ratingCount: ratingCount);

    final osmIndex = _workshops.indexWhere((w) => w.id == workshopId);
    if (osmIndex != -1) _workshops[osmIndex] = rated(_workshops[osmIndex]);
    final customIndex = _customWorkshops.indexWhere((w) => w.id == workshopId);
    if (customIndex != -1) {
      _customWorkshops[customIndex] = rated(_customWorkshops[customIndex]);
      await _persistCustomCoordinates();
    }
    if (_savedWorkshops.containsKey(workshopId)) {
      _savedWorkshops[workshopId] = rated(_savedWorkshops[workshopId]!);
    }
    if (_selectedWorkshop?.id == workshopId) {
      _selectedWorkshop = rated(_selectedWorkshop!);
    }

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
        _reviewsKey,
        jsonEncode({
          for (final entry in _reviewsByWorkshop.entries)
            entry.key: entry.value.map((r) => r.toJson()).toList()
        }));
    if (!_disposed) notifyListeners();
  }

  /// Lista exibida no mapa e no painel. O resultado fica em cache até a
  /// próxima mudança de estado; quem chama recebe uma cópia e pode reordená-la.
  List<Workshop> getFilteredWorkshops(Vehicle? activeVehicle) {
    if (_filteredRevision != _revision ||
        !identical(_filteredVehicle, activeVehicle)) {
      _filtered = _computeFiltered(activeVehicle);
      _filteredRevision = _revision;
      _filteredVehicle = activeVehicle;
    }
    return List.of(_filtered);
  }

  List<Workshop> _computeFiltered(Vehicle? activeVehicle) {
    final custom = _knownCustom
        .where((w) => !w.isExcludedFromDiscovery && _withinCurrentArea(w))
        .toList();
    final nameIds = _nameResultIds;
    final all = <Workshop>[
      ...custom,
      ..._workshops.where((osm) => !custom.any((w) {
            if (w.id == osm.id) return true;
            if (normalizeSearchText(w.name) != normalizeSearchText(osm.name) ||
                w.latitude == null ||
                w.longitude == null ||
                osm.latitude == null ||
                osm.longitude == null) {
              return false;
            }
            return const Distance(roundResult: false).as(
                    LengthUnit.Meter,
                    LatLng(w.latitude!, w.longitude!),
                    LatLng(osm.latitude!, osm.longitude!)) <
                100;
          })),
    ].map((w) {
      final reviews = _reviewsByWorkshop[w.id];
      if (reviews != null && reviews.isNotEmpty) {
        final totalScore = reviews.fold<double>(0, (acc, r) => acc + r.rating);
        final avgRating =
            double.parse((totalScore / reviews.length).toStringAsFixed(1));
        return w.copyWith(
          reviews: reviews,
          rating: avgRating,
          ratingCount: reviews.length,
        );
      }
      return w;
    }).toList();
    final categoryQuery = Workshop.categoryForSearch(_searchQuery);
    final now = DateTime.now();
    final result = all.where((w) {
      if (w.isExcludedFromDiscovery || !_withinCurrentArea(w)) return false;
      if (_selectedCategory != null && !w.matchesCategory(_selectedCategory!)) {
        return false;
      }
      if (categoryQuery != null) {
        if (!w.matchesCategory(categoryQuery)) return false;
      } else if (!(nameIds?.contains(w.id) ?? false) &&
          !_matchesText(w, _searchQuery)) {
        return false;
      }
      if (_onlyOpenNow && isOpenAt(w.openingHours, now) != true) return false;
      if (_onlyCompatibleWithVehicle &&
          activeVehicle != null &&
          w.calculateCompatibility(activeVehicle).percentage < 90) {
        return false;
      }
      return true;
    }).toList();
    // Cadastros da região e OSM usam a mesma ordenação por proximidade.
    _sortByDistance(result);
    return result;
  }

  bool _withinCurrentArea(Workshop w) {
    if (_searchCenter == null) return true;
    final lat = w.latitude, lon = w.longitude;
    if (lat == null || lon == null) return false;
    final box = _activeBounds;
    if (box != null) {
      return lat >= box.south &&
          lat <= box.north &&
          lon >= box.west &&
          lon <= box.east;
    }
    return const Distance(roundResult: false)
            .as(LengthUnit.Meter, _searchCenter!, LatLng(lat, lon)) <=
        _activeRadiusMeters;
  }

  bool _matchesText(Workshop w, String query) {
    final q = normalizeSearchText(query);
    if (q.isEmpty) return true;
    final text = normalizeSearchText([
      w.name,
      w.address,
      w.category,
      w.categoryType.label,
      ...w.additionalCategories.map((c) => c.label),
      ...w.supportedBrands,
      ...w.specialties,
      ...w.services.map((s) => s.name)
    ].join(' '));
    if (text.contains(q)) return true;
    const stopWords = {'de', 'da', 'do', 'das', 'dos', 'e', 'em', 'na', 'no'};
    final tokens =
        q.split(' ').where((token) => !stopWords.contains(token)).toList();
    return tokens.isNotEmpty && tokens.every(text.contains);
  }

  @override
  void dispose() {
    _disposed = true;
    _searchGeneration++;
    _openStreetMapService.dispose();
    _suggestionService?.dispose();
    super.dispose();
  }
}
