import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mecloc/models/quote_request.dart';
import 'package:mecloc/models/workshop.dart';
import 'package:mecloc/providers/quotes_provider.dart';
import 'package:mecloc/providers/workshop_provider.dart';

const _workshop = Workshop(
    id: 'custom_1',
    name: 'Oficina Teste',
    address: 'Rua A, 1',
    latitude: -19.92,
    longitude: -43.94,
    phone: '31999990000',
    isCustomRegistered: true,
    ownerId: 'dono');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('cotações por conta', () {
    test('cada conta vê apenas as próprias cotações e o logout limpa o cache',
        () async {
      final quotes = QuotesProvider();
      addTearDown(quotes.dispose);
      await quotes.syncUser(null);
      final guest = await quotes.recordConfirmedQuote(
          workshop: _workshop, vehicle: null, serviceName: 'Revisão');
      expect(guest.userId, isNull);

      await quotes.syncUser('ana');
      expect(quotes.quotes, isEmpty,
          reason: 'cotações de visitante não migram para a conta');
      final mine = await quotes.recordConfirmedQuote(
          workshop: _workshop, vehicle: null, serviceName: 'Freios');
      expect(mine.userId, 'ana');
      expect(mine.toJson()['userId'], 'ana');

      await quotes.syncUser('bruno');
      expect(quotes.quotes, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('saved_quotes_ana'), isNull,
          reason: 'ao trocar de conta, o cache da anterior é apagado');

      await quotes.syncUser(null);
      expect(quotes.quotes.single.id, guest.id);
    });

    test('cotação restaurada preserva o dono', () {
      final restored = QuoteRequest.fromJson(jsonDecode(jsonEncode({
        'id': 'q1',
        'workshopId': 'w',
        'userId': 'ana',
        'status': 'pending',
      })) as Map<String, dynamic>);
      expect(restored.userId, 'ana');
      expect(
          QuoteRequest.fromJson({'id': 'q2'}).toJson().containsKey('userId'),
          isFalse);
    });
  });

  group('cadastro de oficina', () {
    test('sem dados reais não há selo, nota nem "aberto agora" presumidos', () {
      final restored = Workshop.fromJson({
        'id': 'custom_2',
        'name': 'Nova Oficina',
        'address': 'Rua B, 2',
        'isCustomRegistered': true,
      });
      expect(restored.isVerified, isFalse);
      expect(restored.rating, isNull);
      expect(restored.ratingCount, isNull);
      expect(restored.isOpenNow, isFalse);
    });

    test('campos de confiança não são enviados ao Firestore', () {
      final data = _workshop
          .copyWith(isVerified: true, rating: 5, ratingCount: 99)
          .toFirestore();
      for (final key in [
        'isVerified',
        'rating',
        'ratingCount',
        'reviews',
        'distanceKm',
        'isOpenNow',
        'id'
      ]) {
        expect(data.containsKey(key), isFalse, reason: key);
      }
      expect(data['ownerId'], 'dono');
      expect(data['name'], 'Oficina Teste');
    });

    test('cadastro sem nuvem fica pendente, sem sucesso falso', () async {
      final provider = WorkshopProvider();
      addTearDown(provider.dispose);
      await provider.initialize(searchOnStart: false);
      expect(await provider.registerCustomWorkshop(_workshop), isFalse);
      expect(provider.customWorkshops.single.id, 'custom_1');
    });
  });

  group('avaliações', () {
    test('uma avaliação por pessoa; a média vem das avaliações reais',
        () async {
      final provider = WorkshopProvider();
      addTearDown(provider.dispose);
      await provider.initialize(searchOnStart: false);
      await provider.registerCustomWorkshop(_workshop);
      WorkshopReview review(String author, double rating) => WorkshopReview(
          authorName: author,
          rating: rating,
          comment: '',
          date: '16/11/2026',
          authorId: author);

      await provider.addReview(workshopId: 'custom_1', review: review('ana', 5));
      await provider.addReview(
          workshopId: 'custom_1', review: review('bruno', 3));
      await provider.addReview(workshopId: 'custom_1', review: review('ana', 1));

      final reviews = provider.getReviewsForWorkshop('custom_1');
      expect(reviews, hasLength(2));
      expect(reviews.first.authorId, 'ana');
      expect(reviews.first.rating, 1);
      final workshop = provider.customWorkshops.single;
      expect(workshop.rating, 2.0);
      expect(workshop.ratingCount, 2);
    });
  });
}
