import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Grupo de itens próximos na tela em um dado nível de zoom.
class MarkerCluster<T> {
  MarkerCluster(this.items, this.center);
  final List<T> items;
  final LatLng center;
  bool get isSingle => items.length == 1;
}

/// Agrupa pontos por células de [cellPixels] na projeção Web Mercator.
///
/// Conjuntos pequenos (até [minimumItems]) e zooms a partir de [maxZoom] não
/// são agrupados: cada item mantém seu próprio marcador.
List<MarkerCluster<T>> clusterMarkers<T>(
  List<T> items, {
  required LatLng Function(T) pointOf,
  required double zoom,
  double cellPixels = 64,
  double maxZoom = 16,
  int minimumItems = 30,
}) {
  if (items.length <= minimumItems || zoom >= maxZoom) {
    return [for (final item in items) MarkerCluster([item], pointOf(item))];
  }
  final scale = 256 * math.pow(2, zoom.floorToDouble()).toDouble();
  final cells = <(int, int), List<T>>{};
  for (final item in items) {
    final point = pointOf(item);
    final lat = point.latitude.clamp(-85.0511, 85.0511) * math.pi / 180;
    final x = (point.longitude + 180) / 360 * scale;
    final y =
        (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * scale;
    cells
        .putIfAbsent(
            ((x / cellPixels).floor(), (y / cellPixels).floor()), () => [])
        .add(item);
  }
  return [
    for (final group in cells.values)
      MarkerCluster(
          group,
          group.length == 1
              ? pointOf(group.first)
              : LatLng(
                  group.fold<double>(0, (sum, i) => sum + pointOf(i).latitude) /
                      group.length,
                  group.fold<double>(
                          0, (sum, i) => sum + pointOf(i).longitude) /
                      group.length))
  ];
}
