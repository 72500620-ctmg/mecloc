# Relatório — busca, segurança e UX (16/11/2026)

Branch: `feat/busca-seguranca-ux`. Origem do trabalho: [PROMPT_FABLE_5_2.md](PROMPT_FABLE_5_2.md).

Estado ao final: `flutter analyze` sem problemas, `flutter test` com 138 testes passando (eram 114) e `flutter build web` concluído. A suíte caiu de cerca de 1 minuto para cerca de 25 segundos.

## Ações manuais do time (antes de publicar)

1. **Rotacionar a chave do Stadia Maps.** A chave antiga saiu do código, mas continua no histórico do git. Gere uma nova no painel do Stadia, restrinja-a por domínio/app e informe-a com `--dart-define` (veja `.env.example`). Sem chave, o app usa os tiles do OpenStreetMap.
2. **Publicar as novas regras do Firestore:** `firebase deploy --only firestore:rules`. **As regras não foram executadas no emulador** (a máquina não tinha Node nem Java). Elas foram revisadas à mão; valide no emulador ou no simulador de regras do console antes do deploy.
3. **Criar o índice** que o Firestore pedir na primeira leitura de avaliações (`orderBy createdAt`) e, se necessário, o da consulta de oficinas por `latitude`.
4. **Cotações antigas sem `userId`** deixam de ser acessíveis com as novas regras. Se precisar preservá-las, migre-as pelo console atribuindo o dono.

## O que mudou

### Busca e listagem
- **Digitar não filtra mais a lista nem o mapa.** Só o envio (Enter, botão ou toque numa sugestão) aplica a busca.
- **Sugestões ao digitar:** locais (cidades e bairros), oficinas (conhecidas e remotas), categorias, CEP e buscas recentes. O local vem antes das oficinas que apenas têm o termo no nome. Conferido com o serviço real: "Contagem" traz o município primeiro, e "ofcina joao" encontra "Oficina do João".
- **Busca por nome mais rápida:** Photon regional e global em paralelo, Nominatim só como contingência e Overpass como enriquecimento. Com resultados em mãos, o Overpass ganha no máximo 1,5 s; sem nenhum, o prazo total é de 8 s.
- **Fila de requisições por servidor** (antes era uma fila única e serial para todos).
- **Resultados remotos por nome não são mais descartados** pelo filtro literal local.
- **Categoria digitada não fica mais fixada** nas buscas seguintes.
- **Recuo dos servidores é zerado após um sucesso** (antes só crescia, até 10 minutos).
- **Overpass com timeout de 12 s** (era 5 s) e prévia do Photon depois de 2,5 s sem resposta.
- **Distância a partir do usuário** quando ele está a até 50 km da área buscada; senão, a partir do centro da área. A lista informa qual referência está em uso.
- **"Voltar ao início"** restaura a região do usuário e o raio padrão.
- **Estado vazio** oferece "Buscar como cidade" antes do cadastro, e o cadastro só aparece para quem está logado.
- **Desempenho:** lista filtrada em cache, painel com construção preguiçosa, arraste do painel reconstruindo só os botões ancorados e agrupamento de pins acima de 30 oficinas (abaixo do zoom 16).
- **Oficina Autobahn** virou dado de demonstração (`lib/data/demo_workshops.dart`), injetado em `main.dart`, sem caso especial na busca.
- **Mensagens de erro amigáveis** no lugar de textos técnicos.

### Segurança e integridade
- **Cotações por conta:** campo `userId`, consulta filtrada, cache local por usuário (apagado ao sair) e regras restritas ao dono. Visitante mantém as cotações só no aparelho.
- **Chave do Stadia fora do código.**
- **Cadastro de oficina sem dados forjados:** sem selo "verificada", nota 5.0 ou "aberto agora" presumidos, no cliente e nas regras.
- **Perfis privados** e `role` limitado a `driver` ou `workshop_owner` (sem privilégio nas regras).
- **Avaliações:** exigem conta, uma por usuário e por oficina (`workshop_reviews/{oficina}/reviews/{uid}`), gravadas na nuvem antes de aparecer. A média é calculada das avaliações lidas; o cliente não grava mais o agregado. O comentário padrão inventado ("Excelente serviço…") foi removido.
- **Pin da oficina pelo endereço**, com mini-mapa para ajustar. Antes o pin caía no centro do mapa.
- **Erro real quando o servidor recusa** o cadastro ou a avaliação (o cadastro local é desfeito). Sem conexão, a tela avisa que ficou salvo no aparelho.
- **Imagens:** foto reduzida (640×480) e limitada a 150 kB; link manual só `https`. As regras limitam o tamanho.
- **Oficinas da nuvem por região** (~70 km, até 300), não a coleção inteira.
- **Hosting:** cabeçalhos `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy` e HSTS.
- **Contato OSM** (User-Agent e `email` do Nominatim) via `--dart-define`.

### Interface e novas funcionalidades
- **"Aberto agora" real**, calculado do horário (formato OSM e textos como "Segunda a Sexta: 08:00 - 18:00"). Horário desconhecido não exibe selo.
- **Filtros** "Aberto agora" e "Compatível com meu veículo", e ordenação "Mais bem avaliadas".
- **Item da lista** mostra aberto/fechado, selo "Verificada" e a quantidade de avaliações.
- **Código morto removido:** 8 widgets e 2 telas sem uso (`WorkshopDetailScreen` entre elas; o README foi ajustado e continua listando 6 telas com `push`/`pop`).

## Correção em relação à auditoria

A auditoria dizia que um visitante conseguia cadastrar oficina. **Isso estava errado:** a tela já exigia login no envio. O problema real era só a falha silenciosa quando o Firestore recusava a gravação, e isso foi corrigido.

## O que não foi feito

| Item | Motivo |
|---|---|
| Testes das regras no emulador | Sem Node/Java na máquina. |
| Firebase Storage para imagens | Exige nova dependência nativa; ficou o limite de tamanho. |
| Firebase App Check | Exige dependência nativa e configuração no console. |
| `Content-Security-Policy` no hosting | Pode quebrar o Flutter web (CanvasKit) e precisa de teste no navegador. |
| Minificação e assinatura do release Android | Não dá para validar sem gerar um release assinado. Hoje o release usa a chave de debug e `applicationId` `com.example.mecloc`. |
| Proxy com cache para as APIs do OSM | Recomendado para produção; requer Cloud Functions. |
| Destaque sincronizado lista ↔ pin, avatar fora do campo de busca, tokens de cor | Melhorias de interface da Fase 3 que ficaram para depois. |
| Comparar oficinas, diagnóstico por sintoma, lembretes, compartilhar, painel do dono | Funcionalidades opcionais da Fase 4. |

**Não testei o app manualmente em aparelho ou navegador.** A verificação foi por testes automatizados, compilação web e consultas diretas ao Photon.

## Roteiro de teste manual

1. Digitar "Contag" sem enviar: a lista e os pins não mudam; aparecem sugestões.
2. Tocar na sugestão "Contagem": o mapa vai para a cidade e lista as oficinas de lá.
3. Buscar um CEP (ex.: `30130-000`) e um nome com erro de digitação.
4. Buscar "pneus", depois buscar uma cidade: a categoria não deve continuar aplicada.
5. Arrastar o mapa em área densa: pins agrupados com contagem; tocar aproxima.
6. Arrastar o painel com muitas oficinas: sem travamentos.
7. "Voltar ao início" depois de uma busca por nome distante.
8. Sem rede: mensagem amigável e dados salvos, quando houver.
9. Entrar com a conta A, criar cotação, sair e entrar com a conta B: B não vê a cotação de A.
10. Cadastrar oficina: "Localizar pelo endereço", ajustar o pin, salvar. Conferir que não há selo nem nota.
11. Avaliar uma oficina sem login (deve pedir para entrar) e com login (uma avaliação por conta; a segunda substitui a primeira).
