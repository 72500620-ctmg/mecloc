import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/quote_request.dart';
import '../models/vehicle.dart';
import '../models/workshop.dart';

class QuotesProvider extends ChangeNotifier {
  QuotesProvider({FirebaseAuth? auth, FirebaseFirestore? firestore})
      : _customAuth = auth,
        _customFirestore = firestore;

  // Cotações de visitante: ficam somente neste aparelho.
  static const _guestKey = 'saved_quotes_v1';
  static String _keyForUser(String uid) => 'saved_quotes_$uid';

  final FirebaseAuth? _customAuth;
  final FirebaseFirestore? _customFirestore;
  StreamSubscription<User?>? _authSubscription;
  String? _userId;
  int _syncGeneration = 0;

  List<QuoteRequest> _quotes = [];
  bool _isLoaded = false;

  List<QuoteRequest> get quotes => List.unmodifiable(_quotes);
  bool get isLoaded => _isLoaded;
  String? get userId => _userId;

  String get _storageKey => _userId == null ? _guestKey : _keyForUser(_userId!);

  /// `null` quando o Firebase não está disponível (testes, falha de init).
  CollectionReference<Map<String, dynamic>>? get _collection {
    try {
      return (_customFirestore ?? FirebaseFirestore.instance)
          .collection('quotes');
    } catch (_) {
      return null;
    }
  }

  Future<void> initialize() async {
    try {
      final auth = _customAuth ?? FirebaseAuth.instance;
      _authSubscription =
          auth.authStateChanges().listen((user) => syncUser(user?.uid));
      await syncUser(auth.currentUser?.uid);
    } catch (e) {
      debugPrint('QuotesProvider init fallback: $e');
      await syncUser(null);
    }
  }

  /// Troca o conjunto de cotações para o da conta informada. Cada conta só
  /// enxerga as próprias; ao sair, o cache local da conta é apagado.
  Future<void> syncUser(String? userId) async {
    final generation = ++_syncGeneration;
    final previous = _userId;
    final prefs = await SharedPreferences.getInstance();
    if (generation != _syncGeneration) return;
    if (previous != null && previous != userId) {
      await prefs.remove(_keyForUser(previous));
      if (generation != _syncGeneration) return;
    }
    _userId = userId;
    _quotes = [];
    for (final raw in prefs.getStringList(_storageKey) ?? const <String>[]) {
      try {
        _quotes
            .add(QuoteRequest.fromJson(jsonDecode(raw) as Map<String, dynamic>));
      } catch (_) {/* Ignora somente o registro inválido. */}
    }
    _isLoaded = true;
    notifyListeners();
    if (userId == null) return;

    try {
      final snapshot = await _collection
          ?.where('userId', isEqualTo: userId)
          .limit(200)
          .get()
          .timeout(const Duration(seconds: 8));
      if (snapshot == null || generation != _syncGeneration) return;
      final cloud = <QuoteRequest>[];
      for (final doc in snapshot.docs) {
        try {
          cloud.add(QuoteRequest.fromJson({...doc.data(), 'id': doc.id}));
        } catch (_) {/* Ignora somente o registro inválido. */}
      }
      // Cotações ainda não enviadas à nuvem (offline) são preservadas.
      final cloudIds = {for (final q in cloud) q.id};
      _quotes = [
        ..._quotes.where((q) => !cloudIds.contains(q.id)),
        ...cloud,
      ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _save();
      notifyListeners();
    } catch (e) {
      debugPrint('Firestore fetch quotes fallback: $e');
    }
  }

  @override
  void dispose() {
    _syncGeneration++;
    _authSubscription?.cancel();
    super.dispose();
  }

  /// Normaliza números de telefone brasileiros para o formato do WhatsApp (E.164 sem +)
  static String formatPhoneForWhatsApp(String rawPhone) {
    var digits = rawPhone.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('0')) {
      digits = digits.substring(1);
    }
    if (digits.length == 10 || digits.length == 11) {
      digits = '55$digits';
    }
    return digits;
  }

  /// Monta o texto padronizado e profissional para o orçamento no WhatsApp
  static String generateWhatsAppMessage({
    required Workshop workshop,
    required Vehicle? vehicle,
    required String serviceName,
    String? notes,
  }) {
    final buffer = StringBuffer();
    buffer.writeln('👋 *Olá, equipe da ${workshop.name}!*');
    buffer.writeln('Encontrei sua oficina no aplicativo *MecLoc* e gostaria de solicitar um orçamento.');
    buffer.writeln('');
    buffer.writeln('🛠️ *Serviço desejado:* $serviceName');

    if (vehicle != null) {
      buffer.writeln('');
      buffer.writeln('🚗 *Dados do Veículo:*');
      buffer.writeln('• Modelo: ${vehicle.displayName}');
      if (vehicle.plate.trim().isNotEmpty) {
        buffer.writeln('• Placa: ${vehicle.plate}');
      }
      buffer.writeln('• Motor / Câmbio: ${vehicle.specsSummary}');
    }

    if (notes != null && notes.trim().isNotEmpty) {
      buffer.writeln('');
      buffer.writeln('📝 *Detalhes adicionais:* ${notes.trim()}');
    }

    buffer.writeln('');
    buffer.writeln('Poderiam me informar valores estimados e disponibilidade para atendimento? Obrigado!');
    return buffer.toString();
  }

  /// Monta a URI do WhatsApp pronta para abertura
  static Uri? buildWhatsAppUri({
    required Workshop workshop,
    required Vehicle? vehicle,
    required String serviceName,
    String? notes,
  }) {
    final phone = workshop.phone?.trim();
    if (phone == null || phone.isEmpty) return null;
    final phoneDigits = formatPhoneForWhatsApp(phone);
    if (phoneDigits.isEmpty) return null;

    final message = generateWhatsAppMessage(
      workshop: workshop,
      vehicle: vehicle,
      serviceName: serviceName,
      notes: notes,
    );
    final encodedText = Uri.encodeComponent(message);
    return Uri.parse('https://wa.me/$phoneDigits?text=$encodedText');
  }

  /// Registra a cotação após o usuário confirmar o envio no WhatsApp (local e nuvem)
  Future<QuoteRequest> recordConfirmedQuote({
    required Workshop workshop,
    required Vehicle? vehicle,
    required String serviceName,
    String? notes,
  }) async {
    final phone = workshop.phone?.trim();
    final newQuote = QuoteRequest(
      id: 'quote_${DateTime.now().millisecondsSinceEpoch}',
      workshopId: workshop.id,
      workshopName: workshop.name,
      serviceName: serviceName,
      estimatedPrice: 'Sob consulta via WhatsApp',
      estimatedDeadline: 'A combinar',
      vehicleName: vehicle != null ? vehicle.shortName : 'Veículo geral',
      status: 'sent_whatsapp',
      createdAt: DateTime.now(),
      notes: notes,
      workshopPhone: phone,
      workshopAddress: workshop.address,
      vehicleDetails: vehicle?.displayName,
      userId: _userId,
    );

    _quotes = [newQuote, ..._quotes];
    await _save();
    notifyListeners();

    await _pushToCloud(newQuote);

    return newQuote;
  }

  /// Compatibilidade legado: registra diretamente
  Future<Uri?> createAndRegisterWhatsAppQuote({
    required Workshop workshop,
    required Vehicle? vehicle,
    required String serviceName,
    String? notes,
  }) async {
    await recordConfirmedQuote(
      workshop: workshop,
      vehicle: vehicle,
      serviceName: serviceName,
      notes: notes,
    );

    return buildWhatsAppUri(
      workshop: workshop,
      vehicle: vehicle,
      serviceName: serviceName,
      notes: notes,
    );
  }

  Future<void> addQuoteRequest({
    required String workshopId,
    required String workshopName,
    required String serviceName,
    required String estimatedPrice,
    required String vehicleName,
    String? notes,
    String? workshopPhone,
    String? workshopAddress,
    String? vehicleDetails,
  }) async {
    final newQuote = QuoteRequest(
      id: 'quote_${DateTime.now().millisecondsSinceEpoch}',
      workshopId: workshopId,
      workshopName: workshopName,
      serviceName: serviceName,
      estimatedPrice: estimatedPrice,
      estimatedDeadline: '1 a 2 dias úteis',
      vehicleName: vehicleName,
      status: 'pending',
      createdAt: DateTime.now(),
      notes: notes,
      workshopPhone: workshopPhone,
      workshopAddress: workshopAddress,
      vehicleDetails: vehicleDetails,
      userId: _userId,
    );

    _quotes = [newQuote, ..._quotes];
    await _save();
    notifyListeners();

    await _pushToCloud(newQuote);
  }

  Future<void> updateStatus(String quoteId, String newStatus) async {
    final index = _quotes.indexWhere((q) => q.id == quoteId);
    if (index != -1) {
      _quotes[index].status = newStatus;
      await _save();
      notifyListeners();

      if (_userId == null) return;
      try {
        await _collection?.doc(quoteId).update({'status': newStatus});
      } catch (e) {
        debugPrint('Firestore update quote: $e');
      }
    }
  }

  Future<void> removeQuote(String quoteId) async {
    _quotes = _quotes.where((q) => q.id != quoteId).toList();
    await _save();
    notifyListeners();

    if (_userId == null) return;
    try {
      await _collection?.doc(quoteId).delete();
    } catch (e) {
      debugPrint('Firestore delete quote: $e');
    }
  }

  /// Visitantes não gravam na nuvem: sem conta não há dono para a cotação.
  Future<void> _pushToCloud(QuoteRequest quote) async {
    if (quote.userId == null) return;
    try {
      await _collection?.doc(quote.id).set(quote.toJson());
    } catch (e) {
      debugPrint('Firestore save quote: $e');
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = _quotes.map((q) => jsonEncode(q.toJson())).toList();
    await prefs.setStringList(_storageKey, jsonList);
  }
}
