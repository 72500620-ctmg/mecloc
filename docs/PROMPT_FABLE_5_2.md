# Prompt — Melhorias do MecLoc (busca, listagem, segurança e UX)

> Cole este documento inteiro como instrução para o agente. Ele foi escrito a partir de uma auditoria do código em 16/11/2026 (branch `main`, commit `f89849a`).

---

## 0. Seu papel e como trabalhar

Você é um engenheiro Flutter sênior trabalhando no repositório **MecLoc** (app Flutter mobile + web que encontra oficinas mecânicas via OpenStreetMap, com Firebase Auth/Firestore). O projeto é acadêmico, mas queremos qualidade de produto real.

Regras de trabalho:

1. **Leia antes de alterar.** Antes de cada fase, leia os arquivos citados por completo. Os números de linha deste documento são aproximados.
2. **Trabalhe em uma branch** `feat/busca-seguranca-ux` a partir de `main`. Faça **um commit por item** concluído (mensagens em português, no estilo dos commits existentes: `fix(search): ...`, `feat(map): ...`, `security(firestore): ...`).
3. **Siga a ordem das fases.** A Fase 1 (busca) e a Fase 2 (segurança) são obrigatórias. As Fases 3 e 4 são melhorias; faça-as depois que as anteriores estiverem verdes.
4. **Mantenha a arquitetura** descrita em `.github/copilot-instructions.md`: widgets/validação em `lib/screens` e `lib/widgets`, HTTP em `lib/services`, estado em `lib/providers`, parsing em `lib/models`. Identidade visual centralizada em `lib/theme/app_theme.dart`.
5. **Não quebre os requisitos acadêmicos** listados no `README.md` (Navigator push/pop em 4+ telas, `http` + async/await, loading/erro visíveis, `Form` + `validator`, `ListView.builder`, SharedPreferences, Provider). Se uma mudança mexer em algum deles, mantenha um equivalente.
6. **Verificação obrigatória ao fim de cada fase:**
   ```bash
   flutter analyze        # deve continuar com "No issues found!"
   flutter test           # hoje: 114 testes passando
   ```
   Adicione testes para cada bug corrigido (há bons exemplos em `test/search_regression_test.dart` e `test/automatic_search_test.dart` usando `MockClient`).
7. **Novas dependências:** só adicione se forem necessárias, compatíveis com `flutter_map ^8.3.2` e Flutter 3.41, e diga o motivo no commit. Confira a compatibilidade da versão antes de adicionar.
8. **Não invente comportamento de backend.** Se algo exigir Cloud Functions, implemente a parte do cliente e das regras, e documente a função em `docs/` sem fazer deploy.
9. Ao final, escreva `docs/RELATORIO_FABLE_<data>.md` com o que mudou, o que ficou pendente e como testar manualmente.

---

## 1. Contexto técnico essencial

### Arquivos centrais da busca
| Arquivo | Papel |
|---|---|
| `lib/screens/explore_screen.dart` (~1360 linhas) | Mapa, barra de busca, painel arrastável, lista de resultados |
| `lib/providers/workshop_provider.dart` (~800) | Orquestra a busca (`searchWorkshops`), filtros (`getFilteredWorkshops`), favoritos, avaliações, cadastro |
| `lib/services/open_street_map_service.dart` | Geocodificação (ViaCEP → Nominatim → Photon) e fachada da descoberta |
| `lib/services/workshop_discovery_service.dart` (~700) | Overpass / Photon / Nominatim, backoff, cancelamento, fila de rede |
| `lib/services/discovery_cache.dart` | Cache de áreas e de locais conhecidos (SharedPreferences) |
| `lib/services/map_search_policy.dart` | Quando disparar a busca automática ao mover o mapa |
| `lib/models/workshop.dart` | Modelo, parsing OSM, `categoryForSearch`, compatibilidade |

### Fluxo atual de uma busca por texto (`WorkshopProvider.searchWorkshops(query:)`)
1. Se o termo é palavra de categoria (`Workshop.categoryForSearch`) → busca na área e **fixa** `_selectedCategory`.
2. Senão → **busca por nome** (`searchByName`): Overpass com regex de nome (35 km) → Photon local → Nominatim local → Photon global → Nominatim global.
3. Só se a busca por nome não trouxer nada → tenta **geocodificar o termo como cidade**.

Todas as requisições HTTP passam por uma **fila global serial** (`WorkshopDiscoveryService._networkTail`, estática) com intervalo mínimo de 1 s entre elas.

---

## 2. FASE 1 — Corrigir a pesquisa e a listagem de oficinas (prioridade máxima)

Estes são os problemas que o usuário sente hoje. Para cada item: **problema → causa → correção esperada → critério de aceite**.

### 1.1 Digitar já filtra a lista e o mapa (bug grave de UX)
- **Problema:** ao digitar "Contag" (querendo "Contagem"), a lista esvazia, os pins somem e aparece "Nenhuma oficina encontrada para "Contag"" com o botão "Cadastrar "Contag"".
- **Causa:** `explore_screen.dart` (~linha 580), no `onChanged` do `TextField`, chama `provider.setSearchQuery(value)` a cada tecla, e `getFilteredWorkshops` filtra por `_matchesText`.
- **Correção:** separar **texto digitado** de **consulta aplicada**. Digitar não altera a lista nem o mapa; só o envio (Enter, botão de busca ou toque numa sugestão) aplica a busca. Durante a digitação, mostre um **painel de sugestões** (item 1.2).
- **Aceite:** digitar qualquer texto sem enviar não muda os resultados nem os marcadores. Teste de widget cobrindo isso.

### 1.2 Painel de sugestões (autocomplete) com intenção explícita
Substitua a "adivinhação" sequencial (nome primeiro, cidade depois) por sugestões em que o usuário escolhe a intenção:
- Com o campo focado e vazio: **buscas recentes** (já existem em `recentSearches`) e **atalhos de categoria**.
- Com 3+ caracteres (debounce de ~350 ms, cancelando a consulta anterior):
  - **Categorias** que casam localmente (ex.: "pneu" → "Pneus e borracharias perto de você").
  - **Oficinas conhecidas** (cache local, cadastradas no app e favoritas) por nome. É instantâneo, sem rede.
  - **Locais** (cidades/bairros/CEP) via Photon (`photon.komoot.io/api` com `lat/lon` de proximidade e `osm_tag=place`), que é rápido e tolerante a acentos e erros de digitação. CEP de 8 dígitos usa ViaCEP.
  - **Oficinas remotas por nome** via Photon com `osm_tag` automotivas (já existe `_photonTags`).
- Cada sugestão tem ícone e subtítulo (cidade/UF ou distância). Ao tocar:
  - **Local** → centraliza o mapa e faz a busca de área (`searchWorkshops(customCenter:)`).
  - **Oficina** → anima o mapa até o pin e abre `WorkshopDetailSheet`.
  - **Categoria** → aplica o filtro de categoria na área atual.
- Enter sem escolher sugestão: se a 1ª sugestão for um local com alta confiança, vá para o local; senão, faça a busca por nome (item 1.3).
- Coloque a lógica de sugestões num serviço novo `lib/services/search_suggestion_service.dart` e o estado em `WorkshopProvider` (ou num `SearchProvider` novo, se ficar mais limpo).
- **Aceite:** "Contagem" sugere a cidade de Contagem-MG antes de oficinas que tenham "Contagem" no nome; "auto center silva" sugere oficinas; "30130-000" sugere o endereço do CEP. Acessível com teclado (setas + Enter na web) e leitor de tela (`Semantics`).

### 1.3 Busca por nome lenta (até ~40 s no pior caso)
- **Causa:** `searchByName` executa até 6 consultas **em série**, na fila global com 1 s de intervalo: Overpass (2 endpoints × timeout 7 s) + Photon + Nominatim + Photon global + Nominatim global. Além disso, a regex de nome no Overpass com 7 seletores em 35 km quase sempre estoura o `[timeout:5]`.
- **Correção:**
  - A fila de rate limit deve ser **por host**, não global. Overpass, Photon e Nominatim têm limites independentes. O `NominatimRequestQueue` já existe para o Nominatim; crie o equivalente genérico por host.
  - Execute Photon local e Photon global **em paralelo**. Use Overpass por nome apenas como enriquecimento opcional (ou remova-o da busca por nome) e Nominatim apenas como fallback quando o Photon falhar.
  - Prazo total da busca por nome de **~8 s**, com resultados progressivos (o padrão `onProgress` já existe para a busca de área; reutilize-o).
- **Aceite:** com `MockClient` simulando latência, a busca por nome retorna os primeiros resultados em < 2 s e conclui em ≤ 8 s mesmo com o Overpass travado.

### 1.4 Resultados remotos por nome descartados pelo filtro local
- **Problema:** o Photon encontra "Oficina do João" para a consulta "ofcina joao" (erro de digitação) ou "pneus silva bh", mas a lista mostra 0 resultados.
- **Causa:** depois da busca, `_searchQuery` continua com o termo e `getFilteredWorkshops` reaplica `_matchesText` (substring/tokens exatos) sobre resultados que o servidor já casou com tolerância a erros.
- **Correção:** tenha um **modo de resultado** explícito no provider (`SearchMode.area | name | category`). No modo `name`, a lista é exatamente o que a busca retornou (deduplicado e ordenado); o termo vira apenas o rótulo do chip "Resultados para …". O filtro textual local só se aplica ao "filtrar a lista atual", se você decidir mantê-lo (item 3.4).
- **Aceite:** teste em que o mock do Photon retorna um item cujo nome não contém o termo literal e ele aparece na lista.

### 1.5 Categoria "grudada" após buscar por palavra-chave
- **Causa:** buscar "pneu" chama `_selectedCategory = category` (provider ~linha 330) e a categoria continua ativa nas buscas seguintes, escondendo resultados sem aviso claro.
- **Correção:** a categoria vinda de busca textual vale só para aquela busca e é mostrada como chip removível. Uma nova busca de texto ou de local reseta a categoria, a menos que o usuário a tenha escolhido explicitamente no `FilterChip`.

### 1.6 Backoff dos endpoints nunca é zerado
- **Causa:** `WorkshopDiscoveryService._failures` só cresce; não há `_failures.remove(endpoint)` em caso de sucesso. Depois de algumas falhas isoladas na sessão, cada nova falha deixa o endpoint indisponível por até 10 min.
- **Correção:** zere o contador e o `_unavailableUntil` do endpoint após uma resposta 200 válida. Teste unitário.

### 1.7 Overpass com `[timeout:5]` é curto demais para a área visível
- **Causa:** `_buildQuery` usa `[timeout:5]` para bboxes de até 80 km de diagonal. A resposta volta com `remark` de timeout → `isComplete=false` → aviso "Cobertura limitada" quase sempre.
- **Correção:** use `[timeout:15]` (e o timeout HTTP correspondente, ~18 s, só para Overpass), mantendo os resultados parciais progressivos do Photon enquanto o Overpass não responde. Considere `out center tags qt;` e limitar a bbox pelo zoom.
- **Aceite:** a mensagem "Cobertura limitada" deixa de aparecer na maioria das buscas em zoom ≥ 13 (valide manualmente em BH e SP e registre no relatório).

### 1.8 Distância exibida é relativa ao centro do mapa, não ao usuário
- **Causa:** `_sortByDistance` e `_sorted` calculam `distanceKm` a partir de `_searchCenter` (centro da área buscada). Depois de arrastar o mapa, "800 m" passa a significar "800 m do centro do mapa".
- **Correção:** quando `deviceLocation` for conhecida, a distância exibida e a ordenação "Mais próximas" usam a posição do usuário. Sem localização, use o centro e mostre o rótulo "do centro do mapa".

### 1.9 Performance da lista e do mapa
- **Causas:**
  - `build()` da `ExploreScreen` chama `getFilteredWorkshops` (O(n·m) com cálculos de `Distance`, `copyWith` e ordenação) **a cada frame** em que o painel é arrastado, porque `_sheetExtent` está no `setState` da tela inteira.
  - A lista do painel é `ListView(children: [...results.map(WorkshopListTile)])`, ou seja, todos os itens são construídos de uma vez.
  - Todos os marcadores são desenhados sem agrupamento (centenas em áreas urbanas).
- **Correção:**
  - Memoize o resultado filtrado no provider (recalcule só quando a busca, os filtros, o veículo ativo ou as avaliações mudarem).
  - Mova `_sheetExtent` para um `ValueNotifier<double>` e reconstrua só os botões flutuantes que dependem dele (`ValueListenableBuilder`).
  - Use `CustomScrollView` + `SliverList.builder` (ou `ListView.builder`) no painel, com construção preguiçosa.
  - **Agrupamento de marcadores** (cluster) com contagem; ao tocar, aproxima. Use `flutter_map_marker_cluster` se houver versão compatível com `flutter_map 8`; senão, implemente um agrupamento simples por grade de pixels.
- **Aceite:** arrastar o painel com 300+ oficinas sem jank perceptível (verifique no DevTools em modo profile e registre no relatório).

### 1.10 Remover o "hack" da Autobahn
- A oficina "Centro Automotivo Autobahn" está **hardcoded em três lugares** (`open_street_map_service.dart` ~linha 919, `workshop_provider.dart` `autobahnPartner` e `getFilteredWorkshops`), com um `if (query.contains('autobahn'))` que pula a busca real.
- **Correção:** transforme-a num **dado de demonstração** (seed) carregado como oficina cadastrada (ex.: `assets/seed/partners.json` ou documento no Firestore), sem nenhum caso especial no código de busca. Atualize os testes que dependem disso.

### 1.11 Mensagens de erro e estados
- `_errorMessage = error.toString().replaceFirst('Exception: ', '')` pode exibir textos técnicos (`ClientException: Failed host lookup…`, `TimeoutException…`). Crie um mapeamento de erros para mensagens amigáveis (sem rede, serviço sobrecarregado, tempo esgotado, local não encontrado) em um único lugar.
- O estado vazio de busca por nome deve oferecer: "Buscar '<termo>' como cidade", "Ampliar a área" e só depois "Cadastrar '<termo>'" (e apenas para usuário logado).
- "Voltar ao início" (`_clearFilters`) limpa o texto, mas mantém a área e o raio da busca por nome (que pode chegar a centenas de km). Ele deve voltar à área do usuário (ou à última área do mapa) com o raio padrão.

---

## 3. FASE 2 — Segurança e integridade de dados (obrigatória)

Ordenado por severidade. Para regras do Firestore, crie testes com o **Firebase Emulator** (`@firebase/rules-unit-testing` em `test/firestore_rules/`, com instruções no relatório) ou, no mínimo, documente os casos testados manualmente no emulador.

### 2.1 [CRÍTICO] Cotações de todos os usuários são visíveis e editáveis por qualquer usuário logado
- `firestore.rules`: `match /quotes/{quoteId} { allow read, write: if request.auth != null; }`.
- `QuotesProvider.initialize()` faz `collection('quotes').get()` (a coleção **inteira**) e **substitui** as cotações locais pelas de todos os usuários.
- `QuoteRequest` **não tem `userId`**.
- **Correção:**
  - Adicione `userId` ao modelo e grave-o na criação.
  - Consulte com `.where('userId', isEqualTo: uid)`. Visitante (não logado) fica só no local.
  - Regras: `read, update, delete` somente se `resource.data.userId == request.auth.uid`; `create` somente se `request.resource.data.userId == request.auth.uid`, com validação de campos e tamanhos.
  - Migração: cotações antigas sem `userId` não aparecem para ninguém. Documente isso.

### 2.2 [CRÍTICO] Chave de API do Stadia Maps no código
- `explore_screen.dart` ~linha 46: `String.fromEnvironment('STADIA_MAPS_API_KEY', defaultValue: 'ab59…')`. A chave está versionada no histórico do git.
- **Correção:** remova o `defaultValue` (sem chave → tiles do OSM, fallback que já existe). Documente `--dart-define=STADIA_MAPS_API_KEY=...` no README e num `.env.example`. No relatório, **avise o time para rotacionar a chave** no painel do Stadia e restringi-la por domínio/app. Não tente reescrever o histórico do git.

### 2.3 [ALTO] Oficinas podem ser forjadas (selo "verificada", nota 5.0, "aberto agora")
- `WorkshopRegistrationScreen._save` grava `isVerified: true`, `isOpenNow: true`, `rating: 5.0` e `ratingCount: 1` para **qualquer** cadastro, e `Workshop.fromJson` assume `rating 5.0` como padrão.
- As regras permitem criar com qualquer campo, desde que `ownerId == auth.uid`.
- **Correção:**
  - Cliente: novo cadastro com `isVerified: false`, `rating: null`, `ratingCount: 0`; `isOpenNow` calculado a partir de `openingHours` (ou omitido). Remova os padrões falsos de `fromJson`.
  - Regras de `workshops`:
    - `create`: exige `ownerId == auth.uid`, `isVerified == false`, sem `rating`/`ratingCount`, validação de tipos e de tamanho das strings (nome ≤ 80, descrição ≤ 500 etc.), lat/lng numéricos e dentro do Brasil, e `keys().hasOnly([...])`.
    - `update`: só o dono, sem alterar `ownerId`, `isVerified`, `rating` ou `ratingCount` (`diff().affectedKeys()`).
  - O selo "Verificada" só deve vir de um processo administrativo (documente; não implemente painel admin).

### 2.4 [ALTO] Perfil e papel (`role`) autoatribuíveis; perfis legíveis por todos
- `users/{userId}`: qualquer usuário autenticado lê qualquer perfil (nome e e-mail de todos), e o próprio usuário pode gravar qualquer `role`.
- **Correção:** `read` somente pelo dono. Em `create`/`update`, valide os campos; `role` só pode ser `driver` ou `workshop_owner`, e `role` não deve dar nenhum privilégio de servidor. Se dados públicos de perfil forem necessários (nome do autor da avaliação), grave-os desnormalizados na própria avaliação.

### 2.5 [ALTO] Avaliações não chegam ao servidor e a nota agregada é calculada no cliente
- `addReview` grava em `workshop_reviews/{id}/reviews`, mas **não há regra** para essa coleção (negação por padrão), então a escrita falha em silêncio (`debugPrint`) e a avaliação fica só no aparelho. Depois o cliente tenta gravar `rating`/`ratingCount` em `workshops/{id}`, o que é negado para quem não é dono e seria forjável se fosse permitido.
- **Correção:**
  - Estrutura `workshop_reviews/{workshopId}/reviews/{uid}`: **uma avaliação por usuário** (o id do documento é o uid), regras com `rating` inteiro de 1 a 5, comentário ≤ 500 caracteres, `authorId == auth.uid` e `createdAt == request.time`.
  - A média é calculada **na leitura** (consulta das avaliações da oficina, com limite) ou por Cloud Function (documente). Remova a escrita do agregado pelo cliente.
  - Exija login para avaliar e mostre o erro se a gravação falhar (sem sucesso falso).

### 2.6 [MÉDIO] Cadastro de oficina: falhas silenciosas e localização errada
- Visitante consegue "cadastrar": salva no aparelho, o Firestore rejeita (`ownerId` nulo) e a UI mostra sucesso. **Exija login** e mostre erro real se a gravação no Firestore falhar.
- **Localização:** lat/lng vêm de `searchCenter` (centro do mapa), **não do endereço digitado**, e o pin cai no lugar errado. Geocodifique o endereço com `geocodeCity` e mostre um **mini-mapa para o dono ajustar o pin** antes de salvar.

### 2.7 [MÉDIO] Imagens em base64 dentro do documento e URL de imagem arbitrária
- `_pickImage` grava `data:image/jpeg;base64,...` em `imageUrl` no documento da oficina, que tem limite de 1 MiB e é baixado por todos em `_syncCloudWorkshops`.
- O campo de URL livre faz todos os clientes carregarem uma imagem de qualquer servidor (rastreamento de IP).
- **Correção:** use **Firebase Storage** (`workshops/{workshopId}/{file}`) com regras de dono, `contentType` `image/*` e tamanho < 2 MB; salve só a URL do Storage. Aceite URLs externas apenas `https`, ou remova o campo livre. Se não for adicionar o Storage agora, limite o base64 a ~150 KB e valide o tamanho nas regras.

### 2.8 [MÉDIO] Downloads de coleções inteiras
- `_syncCloudWorkshops` baixa **todas** as oficinas a cada inicialização, o que não escala e facilita a raspagem dos dados.
- **Correção:** consulta por região (geohash com `geoflutterfire_plus` ou faixa de latitude + filtro de longitude no cliente) ligada à área de busca, com `limit`.

### 2.9 [MÉDIO] Dados locais após logout
- `AuthProvider.signOut` não limpa cotações, veículos, favoritos nem o cache de perfil no SharedPreferences. Em aparelho compartilhado, o próximo usuário vê os dados do anterior.
- **Correção:** ao sair, limpe os dados vinculados à conta (mantenha só as preferências do aparelho, como tema) e recarregue os providers.

### 2.10 [MÉDIO] Firebase App Check e hosting
- Ative **Firebase App Check** (Play Integrity / App Attest / reCAPTCHA Enterprise na web) no cliente e documente a ativação do enforcement no console.
- `firebase.json`: adicione cabeçalhos de segurança no hosting: `Content-Security-Policy` (permitindo tiles OSM/Stadia, Firebase, Photon, Nominatim, Overpass, ViaCEP), `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy: geolocation=(self)` e `X-Frame-Options: DENY`. Teste a build web depois (a CSP pode quebrar o CanvasKit; ajuste `script-src`/`wasm-unsafe-eval` conforme necessário).

### 2.11 [BAIXO] Política de uso das APIs públicas do OSM
- Nominatim exige um User-Agent identificável e proíbe uso intenso/automático; na web o User-Agent não pode ser definido. `MecLoc/1.0` não tem contato.
- **Correção:** User-Agent `MecLoc/1.0 (+<url-do-projeto>)` e parâmetro `email` do Nominatim configurável via `--dart-define=OSM_CONTACT_EMAIL` (**não** coloque e-mail fixo no código). No relatório, recomende um proxy com cache (Cloud Function) para produção.

### 2.12 [BAIXO] Build Android
- `applicationId = "com.example.mecloc"` e release assinado com a chave de debug. Documente como configurar `key.properties` (já está no `.gitignore`) e habilite `minifyEnabled`/`shrinkResources` no release. Não gere chaves reais.

---

## 4. FASE 3 — Melhorias de interface (após as Fases 1 e 2)

### 3.1 Barra de busca e painel
- Ao focar a busca, o painel de sugestões ocupa a tela (mobile) ou desce como dropdown (desktop ≥ 840 px), com botão "voltar" e o teclado com ação "Buscar".
- Mostre o **contexto da busca** abaixo da barra: "Oficinas perto de você", "Em Contagem, MG" ou "Resultados para 'silva'", com um X para limpar.
- O avatar de perfil dentro do campo de busca compete com o botão de limpar. Mova o avatar para fora do campo (canto superior direito) ou para a aba Perfil.

### 3.2 Item da lista (`WorkshopListTile`)
- Hierarquia: nome; categoria · distância · "Aberto agora / Fecha às 18h" (quando houver `opening_hours`); nota real (ou "Sem avaliações", nunca 5.0 inventado); selo de compatibilidade quando houver veículo ativo.
- Ações rápidas visíveis: **Rota**, **WhatsApp/Ligar** e **Favoritar**, sem precisar abrir o detalhe.
- Destaque visual sincronizado: tocar no item destaca o pin e centraliza o mapa; tocar no pin rola a lista até o item.

### 3.3 Mapa
- Clusters (item 1.9) com cor da marca e contagem.
- Pin selecionado maior, com o nome em um balão.
- "Buscar nesta área" só aparece quando a busca automática está desligada ou falhou (hoje aparece junto com a automática e as duas competem). Escolha um único modelo e documente: **automática com debounce, mais o botão apenas como recuperação de erro**.

### 3.4 Filtros
- Um botão "Filtros" com contador abre uma folha com: categorias (múltipla escolha), "Aberto agora", "Com WhatsApp", "Avaliação ≥ 4", "Compatível com meu veículo" (o `toggleOnlyCompatible` já existe no provider, mas não tem UI) e raio. Há um `lib/widgets/filter_modal.dart` **não utilizado**: reaproveite-o ou remova-o.
- Ordenação "Mais bem avaliadas".

### 3.5 Acessibilidade e consistência
- `Semantics` nos pins (nome, categoria, distância) e nos botões flutuantes; alvo de toque ≥ 48 px (o "Buscar nesta área" e o "SOS" estão próximos do limite).
- Cores fixas (`AppColors.slateMuted`, `Color(0xFF107C41)`) espalhadas pelas telas devem virar tokens do tema, com contraste AA nos temas claro e escuro.
- Respeite `MediaQuery.disableAnimations` em todas as animações (só a do mapa respeita hoje).

### 3.6 Limpeza de código morto
Os itens abaixo **não são referenciados** por nenhuma tela. Confirme com `grep` e remova (ou integre, se fizer sentido) junto com seus testes:
`lib/widgets/floating_search_bar.dart`, `expandable_bottom_sheet.dart`, `workshop_card.dart`, `workshop_preview_card.dart`, `filter_modal.dart` (veja 3.4), `liquid_glass_nav_bar.dart`, `map_marker_pin.dart`, `vehicle_picker_modal.dart`, `lib/screens/home_screen.dart` e `workshop_detail_screen.dart`. **Atenção:** o README cita `WorkshopDetailScreen` como uma das telas com `Navigator.push`. Se removê-la, garanta 4+ telas com push/pop e atualize o README.

---

## 5. FASE 4 — Novas funcionalidades (opcional; escolha 2 ou 3 e justifique)

1. **"Aberto agora" real:** parser simples do formato OSM `opening_hours` (`Mo-Fr 08:00-18:00; Sa 08:00-12:00`) com testes; filtro e selo na lista.
2. **Comparar oficinas:** selecionar 2 ou 3 oficinas e ver lado a lado distância, nota, horário, especialidades e compatibilidade.
3. **Diagnóstico guiado por sintoma:** "Meu carro está…" (barulho ao frear, luz da injeção, pneu furado) → sugere a categoria e as especialidades e já filtra o mapa. Pode usar o `EmergencyModal` existente como base.
4. **Lembretes de revisão:** a garagem já calcula revisões por km; adicione uma notificação local (`flutter_local_notifications`) quando faltar menos de 500 km ou 15 dias, com atalho para buscar oficinas da especialidade.
5. **Compartilhar oficina:** link/texto com nome, endereço e link de rota (`share_plus`).
6. **Modo offline:** quando sem rede, exiba as últimas áreas em cache com um aviso claro de "dados de <data>" (o `DiscoveryCache` já guarda isso; falta UI).
7. **Painel do dono de oficina:** em "Minhas oficinas", mostrar avaliações recebidas e responder a elas (com regras: só o dono da oficina responde).

---

## 6. Testes que devem existir ao final

- `test/search_typing_test.dart`: digitar não filtra a lista nem o mapa (1.1).
- `test/search_suggestions_test.dart`: ordem e tipos das sugestões, debounce, cancelamento, CEP (1.2).
- `test/search_regression_test.dart` (ampliar): busca por nome com Overpass travado conclui em ≤ 8 s; resultado com erro de digitação aparece (1.3, 1.4).
- `test/discovery_backoff_test.dart`: o backoff zera após sucesso (1.6).
- `test/workshop_provider_test.dart` (ampliar): a categoria não persiste após uma nova busca; a distância é medida a partir do usuário (1.5, 1.8).
- `test/quotes_provider_test.dart`: consulta filtrada por `userId`; logout limpa os dados (2.1, 2.9).
- `test/workshop_registration_test.dart`: cadastro não grava `isVerified`/`rating`; exige login (2.3, 2.6).
- Regras do Firestore: casos de permitir/negar para `quotes`, `users`, `workshops` e `workshop_reviews` (Fase 2).

Os testes atuais demoram cerca de 1 min porque usam `Duration` reais (intervalo de 1 s na fila). Ao mexer na fila (1.3), injete o relógio/`minimumRequestInterval` para que os testes rodem sem esperas reais.

---

## 7. Definição de pronto

- [ ] Fases 1 e 2 implementadas, cada item com commit próprio.
- [ ] `flutter analyze` sem issues e `flutter test` 100% verde.
- [ ] `firestore.rules` atualizado e testado no emulador (casos documentados).
- [ ] Nenhuma chave, e-mail ou segredo novo no código.
- [ ] README atualizado (dart-defines, novas telas e requisitos acadêmicos ainda mapeados).
- [ ] `docs/RELATORIO_FABLE_<data>.md` com: mudanças, decisões, pendências, checklist de teste manual (busca por cidade, por CEP, por nome com erro de digitação, por categoria, arrastar mapa, offline, logout, cadastro de oficina, avaliação) e a **ação manual do time: rotacionar a chave do Stadia Maps e publicar as novas regras do Firestore**.
