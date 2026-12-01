-- ============================================================
-- Santo Favo — Natal 2026 — Atualização 2 (01/12)
-- Ordem e nomes das categorias + produtos de "Outras delícias".
-- Não mexe em datas, pedidos nem nos outros produtos. Pode rodar mais de uma vez.
-- ============================================================

BEGIN;

-- Categorias: ordem e nomes
UPDATE categorias SET ordem = 1, nome = 'Caixinhas para presente' WHERE slug = 'caixas';
UPDATE categorias SET ordem = 2, nome = 'Sobremesas de Natal'     WHERE slug = 'sobremesas-natal';
UPDATE categorias SET ordem = 3, nome = 'Bolos'                   WHERE slug = 'bolos';
UPDATE categorias SET ordem = 4, nome = 'Pães de mel'             WHERE slug = 'pao-de-mel-avulso';
UPDATE categorias SET ordem = 5, nome = 'Outras delícias'         WHERE slug = 'do-cardapio';

-- Outras delícias
UPDATE produtos SET preco = 26, ordem = 1
  WHERE campanha = 'natal-2026' AND nome = 'Crocante de pão de mel';

-- Barrinhas: um produto só, o cliente escolhe o sabor (cada sabor vira um item na cesta)
UPDATE produtos SET
  nome       = 'Barrinha',
  subtitulo  = '4 sabores · escolha o seu',
  descricao  = 'Barrinhas de chocolate Santo Favo. Escolha o seu sabor favorito.',
  preco      = 22,
  imagem_url = 'img/natal/card/barrinhas.jpg',
  ordem      = 2,
  config     = '{"rotulo": "Escolha o sabor", "variacoes": [
                 {"nome": "Fudge e framboesa", "preco": 22},
                 {"nome": "Amendoim", "preco": 22},
                 {"nome": "Doce de leite, queijo e ameixa", "preco": 22, "imagem": "img/natal/card/barrinha_queijo_ameixa_cortada.jpg"},
                 {"nome": "Avelã, café e banana", "preco": 22, "imagem": "img/natal/card/barrinha_avela_cortada.jpg"}
               ]}'::jsonb
  WHERE campanha = 'natal-2026' AND nome IN ('Barrinhas', 'Barrinha');

UPDATE produtos SET
  nome       = 'Barra de chocolate recheada de caramelo salgado',
  descricao  = 'Barra de chocolate Santo Favo recheada de caramelo salgado.',
  preco      = 55,
  imagem_url = 'img/barra_caramelo.jpg',
  ordem      = 3
  WHERE campanha = 'natal-2026'
    AND nome IN ('Barra de chocolate recheada', 'Barra de chocolate recheada de caramelo salgado');

COMMIT;
