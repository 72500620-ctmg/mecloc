import '../models/workshop.dart';

/// Oficinas de demonstração. São injetadas na composição do app (`main.dart`)
/// e tratadas como qualquer cadastro: a busca não tem caso especial para elas.
const demoWorkshops = <Workshop>[
  Workshop(
    id: 'partner:autobahn:001',
    name: 'Centro Automotivo Autobahn',
    address: 'Rua Bonfim, 374 - Bonfim, Belo Horizonte - MG',
    phone: '(31) 3567-0148',
    whatsappPhone: '3135670148',
    openingHours: 'Segunda a Sexta: 08:00 - 18:00',
    latitude: -19.9101,
    longitude: -43.9485,
    category: 'Oficina mecânica',
    categoryType: WorkshopCategory.mechanic,
    isCustomRegistered: true,
    supportedBrands: [
      'Volkswagen',
      'Audi',
      'BMW',
      'Mercedes-Benz',
      'Todas as marcas'
    ],
    specialties: [
      'Injeção Eletrônica',
      'Câmbio Automático',
      'Motor',
      'Freios e Suspensão'
    ],
    description:
        'Oficina especializada em mecânica geral, diagnóstico eletrônico computadorizado e manutenção preventiva.',
  ),
];
