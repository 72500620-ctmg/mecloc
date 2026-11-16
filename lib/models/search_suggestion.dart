import 'package:latlong2/latlong.dart';

import 'workshop.dart';

enum SuggestionKind { recent, category, workshop, place }

/// Sugestão exibida enquanto a pessoa digita. O tipo deixa a intenção
/// explícita: ir a um local, abrir uma oficina ou filtrar por serviço.
class SearchSuggestion {
  const SearchSuggestion.recent(this.title)
      : kind = SuggestionKind.recent,
        subtitle = 'Busca recente',
        category = null,
        workshop = null,
        point = null;

  const SearchSuggestion.category(WorkshopCategory this.category,
      {required this.title})
      : kind = SuggestionKind.category,
        subtitle = 'Serviço · na região do mapa',
        workshop = null,
        point = null;

  const SearchSuggestion.workshop(Workshop this.workshop,
      {required this.title, required this.subtitle})
      : kind = SuggestionKind.workshop,
        category = null,
        point = null;

  /// [point] nulo indica um local que ainda precisa ser geocodificado (CEP).
  const SearchSuggestion.place(
      {required this.title, required this.subtitle, this.point})
      : kind = SuggestionKind.place,
        category = null,
        workshop = null;

  final SuggestionKind kind;
  final String title;
  final String subtitle;
  final WorkshopCategory? category;
  final Workshop? workshop;
  final LatLng? point;
}
