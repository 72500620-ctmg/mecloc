import 'dart:async';

/// Converte falhas técnicas em mensagens que a pessoa consegue agir sobre.
/// Mensagens escritas pelo próprio app (`Exception('...')`) são preservadas.
String friendlyErrorMessage(Object error) {
  if (error is TimeoutException) {
    return 'A consulta demorou demais. Tente novamente em instantes.';
  }
  final raw = error.toString();
  final lower = raw.toLowerCase();
  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('clientexception') ||
      lower.contains('xmlhttprequest') ||
      lower.contains('network is unreachable') ||
      lower.contains('connection')) {
    return 'Sem conexão com o serviço de mapas. Verifique a internet e tente novamente.';
  }
  if (error is FormatException || error is TypeError) {
    return 'O serviço de mapas respondeu de forma inesperada. Tente novamente.';
  }
  if (lower.contains('http 429') || lower.contains('http 5')) {
    return 'O serviço de mapas está sobrecarregado. Tente novamente em instantes.';
  }
  if (error is Exception && raw.startsWith('Exception: ')) {
    return raw.substring('Exception: '.length);
  }
  if (error is ArgumentError) {
    return error.message?.toString() ?? 'Área de busca inválida.';
  }
  return 'Não foi possível concluir a busca. Tente novamente.';
}
